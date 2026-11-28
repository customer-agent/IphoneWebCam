import XCTest
@testable import LANCam

final class AddressTests: XCTestCase {
    func testAcceptsPrivateLANAndTrustedHTTPS() throws {
        for value in ["http://10.0.0.1:8080", "http://192.168.1.10:8080/",
                      "http://172.16.0.2", "http://172.31.255.254", "http://169.254.1.2",
                      "http://camera.local:8080", "https://camera.example.com"] {
            XCTAssertNotNil(try receiverURL(value), value)
        }
    }

    func testRejectsPublicHTTPAndMalformedAddresses() {
        for value in ["http://8.8.8.8", "http://172.15.0.1", "http://172.32.0.1",
                      "http://192.168.1.256", "http://10.a.1.2.3", "http://10..1.2.3",
                      "http://10.01.2.3", "http://192.168.1.1:0", "http://192.168.1.1:65536",
                      "ftp://192.168.1.1", "http://user:secret@192.168.1.1",
                      "http://192.168.1.1/api", "https://example.com/?token=secret",
                      "https://example.com/#secret", "not a URL"] {
            XCTAssertThrowsError(try receiverURL(value), value)
        }
    }
}
