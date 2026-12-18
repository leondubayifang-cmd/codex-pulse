import ServiceManagement
import Testing
import PulseCore

struct LoginItemTests {
    @Test func statusIsReadOnlyAndApprovalIsNeverOverridden() {
        var writes = 0
        for state in [SMAppService.Status.enabled, .requiresApproval, .notRegistered, .notFound] {
            let label = LoginItemCommand.status.run(status: { state }, register: { writes += 1 })
            #expect(label == LoginItemCommand.label(state))
            if state == .enabled || state == .requiresApproval {
                _ = LoginItemCommand.enable.run(status: { state }, register: { writes += 1 })
            }
        }
        #expect(writes == 0)
        #expect(LoginItemCommand.label(.requiresApproval) != LoginItemCommand.label(.notRegistered))
    }

    @Test func missingServiceAllowsOneExplicitRegistrationAttempt() {
        var state = SMAppService.Status.notFound
        let result = LoginItemCommand.enable.run(status: { state }, register: { state = .enabled })
        #expect(result == "enabled")
    }

    @Test func explicitOptInReadsBackTheActualResultAndDoesNotRegisterTwice() {
        var state = SMAppService.Status.notRegistered
        var writes = 0
        for _ in 0..<2 {
            let label = LoginItemCommand.enable.run(status: { state }, register: {
                writes += 1
                state = .requiresApproval
            })
            #expect(label == "approval-required")
        }
        #expect(writes == 1)
    }
}
