/// Encodes a missing value as null, where a plain optional leaves its key out. The server tells the
/// two apart: null clears a field and a missing key keeps it, and PostgREST finds a function by the
/// full set of keys.
@propertyWrapper
struct ExplicitNull<Value: Encodable>: Encodable {
    var wrappedValue: Value?

    // Written out so structs holding one still take a plain optional in their initializer.
    // swiftlint:disable:next unneeded_synthesized_initializer
    init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

extension ExplicitNull: Sendable where Value: Sendable {}
