import ApplicationServices
import Testing
@testable import KeyScribeApp
@testable import KeyScribeKit

struct ContextProbeTests {
    @Test(arguments: [
        (AXError.cannotComplete, AXError.success, "AXSecureTextField" as String?, FieldSecurity.unknown),
        (.noValue, .failure, nil, .normal),
        (.attributeUnsupported, .failure, nil, .unknown),
        (.apiDisabled, .success, "AXSecureTextField", .unknown),
        (.failure, .success, "AXSecureTextField", .unknown),
        (.success, .success, "AXSecureTextField", .secure),
        (.success, .success, "AXSearchField", .normal),
        (.success, .success, nil, .unknown),
        (.success, .noValue, nil, .normal),
        (.success, .attributeUnsupported, nil, .normal),
        (.success, .cannotComplete, nil, .unknown),
    ])
    func classifiesFocusedField(focused: AXError, subrole: AXError, value: String?, expected: FieldSecurity) {
        #expect(ContextProbe.fieldSecurity(focused: focused, subrole: subrole, value: value) == expected)
    }
}
