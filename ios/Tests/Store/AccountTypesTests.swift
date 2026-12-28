import XCTest
@testable import Fubiao

final class AccountTypesTests: XCTestCase {
    func testOnlyDefaultAndRealUUIDsNameASpace() throws {
        let id = UUID()
        XCTAssertEqual(AccountSpaceID(key: "default"), .standard)
        XCTAssertEqual(AccountSpaceID(key: id.uuidString), .account(id))
        XCTAssertEqual(AccountSpaceID.account(id).key, id.uuidString.lowercased())
        for bad in ["", "..", "../default", "accounts/x", "\(id.uuidString)/..", "nope"] {
            XCTAssertNil(AccountSpaceID(key: bad), bad)
            XCTAssertThrowsError(try JSONDecoder().decode(AccountSpaceID.self, from: JSONEncoder().encode(bad)), bad)
        }
        XCTAssertEqual(try JSONDecoder().decode(AccountSpaceID.self, from: JSONEncoder().encode(AccountSpaceID.account(id))), .account(id))
    }

    func testBudgetAndStorageCodesAreNeverAutoRetriedAndHaveMessages() {
        XCTAssertEqual(ServiceErrorCode.neverAutoRetried.count, 8)
        for code in ServiceErrorCode.neverAutoRetried { XCTAssertNotNil(ServiceErrorCode.message(for: code), code) }
        XCTAssertNil(ServiceErrorCode.message(for: "something_newer"))
    }

    func testFakeKeepsPendingContentUntilTheUserSaysSo() async throws {
        let access: any AccountAccess = InMemoryAccountAccess()
        let fake = access as! InMemoryAccountAccess
        let server = try await access.probe(address: HostedService.defaultAddress)
        XCTAssertEqual(server.login, .email)
        _ = try await access.requestEmailCode(server, email: "a@example.invalid", inviteCode: nil)
        await XCTAssertThrowsAccount(.loginFailed) {
            _ = try await access.signIn(server, email: "a@example.invalid", code: "000000", inviteCode: nil,
                                        deviceName: "iPhone", enableReminders: true)
        }
        let account = try await access.signIn(server, email: "a@example.invalid", code: InMemoryAccountAccess.code,
                                              inviteCode: nil, deviceName: "iPhone", enableReminders: true)
        let space = await access.currentSpace()
        XCTAssertEqual(space, account.space)

        let pending = PendingUploads(records: 2, attachments: 1)
        await fake.set(pending: pending)
        var result = try await access.signOut(leavingPendingOnDevice: false)
        XCTAssertEqual(result, .needsConfirmation(pending))
        let unchanged = await access.currentSpace()
        XCTAssertEqual(unchanged, account.space)
        result = try await access.signOut(leavingPendingOnDevice: true)
        XCTAssertEqual(result, .signedOut(keptOnDevice: true))
        let after = await access.currentSpace()
        XCTAssertEqual(after, .standard)
    }

    private func XCTAssertThrowsAccount(_ expected: AccountError, _ body: () async throws -> Void,
                                        file: StaticString = #filePath, line: UInt = #line) async {
        do { try await body(); XCTFail("no error", file: file, line: line) }
        catch { XCTAssertEqual(error as? AccountError, expected, file: file, line: line) }
    }
}
