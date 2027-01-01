import Supabase
import UIKit

/// Reads a receipt with the vision model behind the `scan-receipt` function. Only for members who
/// agreed to it; the reading on the device stays the fallback.
enum ReceiptRemoteReader {
    struct Request: Encodable, Sendable {
        var image: String
        var mimeType = "image/jpeg"
        /// The same for every photo of one expense, which counts as one scan.
        var scanId: UUID
    }

    struct Response: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            var name: String
            var quantity: Double?
            var amountMinor: Int
        }

        var merchant: String?
        /// yyyy-MM-dd
        var date: String?
        var totalMinor: Int?
        var depositMinor: Int?
        var items: [Item]

        func receipt(calendar: Calendar) -> ParsedReceipt {
            ParsedReceipt(
                merchant: merchant,
                date: date.flatMap { Self.noon(of: $0, calendar: calendar) },
                totalMinor: totalMinor,
                items: items.map { .init(name: $0.name, amountMinor: $0.amountMinor, quantity: $0.quantity) },
                depositMinor: depositMinor ?? 0
            )
        }

        /// Noon, so that a time zone change doesn't move the expense to another day.
        private static func noon(of text: String, calendar: Calendar) -> Date? {
            let parts = text.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
        }
    }

    /// The AI scans used of this month's on Free, or of today's on Pro.
    struct Allowance: Decodable, Sendable {
        var used: Int
        var allowed: Int
        var monthly: Bool
    }

    static func allowance() async -> Allowance? {
        guard let client = SupabaseClientProvider.shared else { return nil }
        let rows: [Allowance]? = try? await client.rpc("my_receipt_scan_allowance").execute().value
        return rows?.first
    }

    private static let longEdge: CGFloat = 1800
    /// A little longer than the function gives the model, so a slow answer still arrives.
    private static let timeout: Duration = .seconds(100)

    enum Outcome: Sendable {
        case read(ParsedReceipt)
        /// The server can't be reached, failed or took too long, with the reason in a few words.
        case unavailable(String)
        /// The account has had all the scans its plan includes for now.
        case limitReached
    }

    /// Pages are sent together, each with its own time to answer, and joined in order.
    static func read(_ images: [UIImage], scanId: UUID, calendar: Calendar = AppPreferences.calendar) async -> Outcome {
        guard let client = SupabaseClientProvider.shared else { return .unavailable("no server configured") }
        let pages = images.compactMap(jpeg)
        guard pages.count == images.count else { return .unavailable("couldn't prepare the photo") }
        let answers = await withTaskGroup(of: (Int, Outcome).self) { group in
            for (index, page) in pages.enumerated() {
                group.addTask {
                    let answer = await OnDeviceCategoryModel.firstAnswer(within: timeout) { () -> Outcome? in
                        do {
                            let response: Response = try await client.functions.invoke(
                                "scan-receipt",
                                options: FunctionInvokeOptions(body: Request(image: page.base64EncodedString(), scanId: scanId))
                            )
                            return .read(response.receipt(calendar: calendar))
                        } catch {
                            return outcome(for: error)
                        }
                    }
                    return (index, answer ?? .unavailable("timeout"))
                }
            }
            var answers = [Outcome](repeating: .unavailable("timeout"), count: pages.count)
            for await (index, answer) in group { answers[index] = answer }
            return answers
        }
        return joined(answers)
    }

    static func outcome(for error: any Error) -> Outcome {
        if let error = error as? FunctionsError, case .httpError(let status, _) = error {
            return status == 429 ? .limitReached : .unavailable("server error \(status)")
        }
        switch (error as? URLError)?.code {
        case .timedOut: return .unavailable("timeout")
        case .notConnectedToInternet, .networkConnectionLost: return .unavailable("offline")
        default: return .unavailable("request failed")
        }
    }

    /// One reading from all the pages. A page that wasn't read leaves the whole receipt to the device.
    static func joined(_ pages: [Outcome]) -> Outcome {
        var combined = ParsedReceipt()
        var failure: String?
        for page in pages {
            switch page {
            case .read(let receipt): combined.append(receipt)
            case .unavailable(let reason): failure = reason
            case .limitReached: return .limitReached
            }
        }
        return failure.map { .unavailable($0) } ?? .read(combined)
    }

    /// The photo scaled down to what the model needs, so the upload stays small.
    static func jpeg(_ image: UIImage) -> Data? {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let ratio = min(1, longEdge / max(pixels.width, pixels.height, 1))
        let size = CGSize(width: (pixels.width * ratio).rounded(), height: (pixels.height * ratio).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.7) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Why the server's reading is set aside for the one made on the device, or nil to use it.
    static func rejection(local: ParsedReceipt, remote: ParsedReceipt) -> String? {
        if remote.items.isEmpty { return "AI found no items" }
        if !remote.isReconciled, local.isReconciled { return "AI result didn't match the total" }
        return nil
    }

    /// The server's reading unless it failed, found nothing, or doesn't add up while the one made
    /// on the device does.
    static func preferred(local: ParsedReceipt, remote: ParsedReceipt?) -> ParsedReceipt {
        guard var remote, rejection(local: local, remote: remote) == nil else { return local }
        remote.merchant = remote.merchant ?? local.merchant
        remote.date = remote.date ?? local.date
        return remote
    }
}
