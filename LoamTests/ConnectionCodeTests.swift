import XCTest
@testable import Loam

final class ConnectionCodeTests: XCTestCase {
    func testTypedCodeLosesSeparatorsAndBecomesUppercase() {
        XCTAssertEqual(ConnectionCode.parse("abcd-23"), "ABCD23")
        XCTAssertEqual(ConnectionCode.parse("abcd 2345"), "ABCD2345")
    }

    func testTypingStopsAtEightCharacters() {
        XCTAssertEqual(ConnectionCode.parse("ABCD2345X"), "ABCD2345")
    }

    func testCharactersNoCodeUsesAreDropped() {
        XCTAssertEqual(ConnectionCode.parse("A0B1CIDO"), "ABCD")
        XCTAssertTrue(ConnectionCode.hasConfusingCharacter("AB0"))
        XCTAssertTrue(ConnectionCode.hasConfusingCharacter("o"))
        XCTAssertFalse(ConnectionCode.hasConfusingCharacter("AB2-"))
    }

    func testFindsTheCodeInAPastedInvitation() {
        XCTAssertEqual(ConnectionCode.parse("Let’s split expenses in Loam. My code: WXYZ-6789"), "WXYZ6789")
        XCTAssertEqual(ConnectionCode.parse("Mój kod: WXYZ6789.\nhttps://apps.apple.com/app/id6809904711"), "WXYZ6789")
    }

    func testFindsALowercaseCodeInAMessage() {
        XCTAssertEqual(ConnectionCode.parse("my code: wxyz-6789"), "WXYZ6789")
        XCTAssertEqual(ConnectionCode.parse("Split expenses with me, my code: wxyz-6789"), "WXYZ6789")
        XCTAssertEqual(ConnectionCode.parse("Expenses together: ABCD-EFGH"), "ABCDEFGH")
    }

    func testRecognizesTheMembersOwnCode() {
        XCTAssertTrue(ConnectionCode.matches("ABCD2345", "ABCD2345"))
        XCTAssertTrue(ConnectionCode.matches("my code: abcd-2345", "ABCD2345"))
        XCTAssertFalse(ConnectionCode.matches("WXYZ6789", "ABCD2345"))
        XCTAssertFalse(ConnectionCode.matches("ABCD", "ABCD2345"))
        XCTAssertFalse(ConnectionCode.matches("ABCD2345", nil), "Without a code of their own, nothing matches")
    }

    func testGroupsAFullCode() {
        XCTAssertEqual(ConnectionCode.grouped("ABCD2345"), "ABCD-2345")
        XCTAssertEqual(ConnectionCode.grouped("ABC"), "ABC")
    }
}
