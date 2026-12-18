import Testing
@testable import KeyScribeKit

struct FieldSecurityTests {
    @Test(arguments: [
        (FieldSecurity.normal, FieldSecurity.normal, FieldSecurity.normal),
        (.normal, .unknown, .unknown), (.normal, .secure, .secure),
        (.unknown, .normal, .unknown), (.unknown, .unknown, .unknown), (.unknown, .secure, .secure),
        (.secure, .normal, .secure), (.secure, .unknown, .secure), (.secure, .secure, .secure),
    ])
    func joiningKeepsTheMostProtectiveReading(left: FieldSecurity, right: FieldSecurity, expected: FieldSecurity) {
        #expect(left.joined(with: right) == expected)
    }

    @Test func onlyAConfirmedNormalFieldAllowsCloudRewrite() {
        #expect(!FieldSecurity.normal.keepsTakeLocal)
        #expect(FieldSecurity.unknown.keepsTakeLocal)
        #expect(FieldSecurity.secure.keepsTakeLocal)
    }
}
