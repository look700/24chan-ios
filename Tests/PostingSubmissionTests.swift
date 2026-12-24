import XCTest
@testable import Reader2ch

final class PostingSubmissionTests: XCTestCase {
    private func response(status: Int = 200, host: String = "2ch.su") throws -> HTTPURLResponse {
        let url = try XCTUnwrap(URL(string: "https://\(host)/user/posting?nc=1"))
        return try XCTUnwrap(HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        ))
    }

    func testAcceptedPostWithIntegerNumber() throws {
        let result = try PostingAPI.parseSubmissionResponse(
            data: Data(#"{"result":1,"num":12345}"#.utf8),
            response: response(),
            expectedHost: "2ch.su"
        )
        guard case .posted(let number) = result else {
            return XCTFail("Ожидался подтверждённый номер поста")
        }
        XCTAssertEqual(number, 12345)
    }

    func testAcceptedPostWithStringNumber() throws {
        let result = try PostingAPI.parseSubmissionResponse(
            data: Data(#"{"result":"1","thread":"12345"}"#.utf8),
            response: response(),
            expectedHost: "2ch.su"
        )
        guard case .posted(let number) = result else {
            return XCTFail("Ожидался номер из строкового поля thread")
        }
        XCTAssertEqual(number, 12345)
    }

    func testAcceptedPostWithoutNumberIsNotTreatedAsFailure() throws {
        let result = try PostingAPI.parseSubmissionResponse(
            data: Data(#"{"result":1}"#.utf8),
            response: response(),
            expectedHost: "2ch.su"
        )
        guard case .acceptedWithoutNumber = result else {
            return XCTFail("Подтверждённую публикацию без номера нельзя повторять")
        }
    }

    func testExplicitClientRejectionIsSafeToRetryAfterCorrection() {
        XCTAssertThrowsError(try PostingAPI.parseSubmissionResponse(
            data: Data(#"{"result":0,"error":"Неверная CAPTCHA"}"#.utf8),
            response: try response(status: 400),
            expectedHost: "2ch.su"
        )) { error in
            guard let failure = error as? PostSubmissionFailure else {
                return XCTFail("Ожидался типизированный отказ")
            }
            XCTAssertFalse(failure.mayHaveBeenAccepted)
        }
    }

    func testServerFailureRequiresManualThreadCheck() {
        XCTAssertThrowsError(try PostingAPI.parseSubmissionResponse(
            data: Data(#"{"error":"Временная ошибка"}"#.utf8),
            response: try response(status: 503),
            expectedHost: "2ch.su"
        )) { error in
            guard let failure = error as? PostSubmissionFailure else {
                return XCTFail("Ожидалась типизированная неопределённость")
            }
            XCTAssertTrue(failure.mayHaveBeenAccepted)
        }
    }

    func testUnexpectedRedirectHostRequiresManualThreadCheck() {
        XCTAssertThrowsError(try PostingAPI.parseSubmissionResponse(
            data: Data(#"{"result":1,"num":12345}"#.utf8),
            response: try response(host: "unexpected.example"),
            expectedHost: "2ch.su"
        )) { error in
            guard let failure = error as? PostSubmissionFailure else {
                return XCTFail("Ожидалась типизированная неопределённость")
            }
            XCTAssertTrue(failure.mayHaveBeenAccepted)
        }
    }

    func testDraftsAndUncertainSubmissionFlagsAreExcludedFromBackup() {
        XCTAssertFalse(Backup.allowed("composeDraftLibrary"))
        XCTAssertFalse(Backup.allowed("postSubmissionUncertain.b.123"))
        XCTAssertFalse(Backup.allowed("fourChanPostSubmissionUncertain.b.123"))
        XCTAssertFalse(Backup.allowed("draft.b.123"))
    }
}
