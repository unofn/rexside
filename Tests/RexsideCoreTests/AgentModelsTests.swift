import Foundation
import Testing
@testable import RexsideCore

@Suite struct AgentModelsTests {
    func agent(_ id: String, _ state: AgentState, since: TimeInterval, session: String = "s") -> Agent {
        Agent(location: BlockLocation(sessionID: session, windowID: "w", blockID: id), sessionLabel: session,
              status: StatusRecord(state: state, updatedAt: Date(timeIntervalSince1970: since)),
              since: Date(timeIntervalSince1970: since))
    }

    @Test func overviewOrderPutsBlockedFirstThenDoneErrorWorkingIdle() {
        let list = [agent("i", .idle, since: 1), agent("w", .working, since: 2), agent("e", .error, since: 3),
                    agent("d", .done, since: 4), agent("b", .blocked, since: 5)]
        #expect(list.sorted(by: Agent.overviewOrder).map(\.id) == ["b", "d", "e", "w", "i"])
    }

    @Test func withinAStateTheLongestWaitingComesFirst() {
        let list = [agent("new", .blocked, since: 100), agent("old", .blocked, since: 10)]
        #expect(list.sorted(by: Agent.overviewOrder).map(\.id) == ["old", "new"])
    }

    @Test func unknownStateCountsAsIdle() {
        #expect(AgentState(reported: "paused") == .idle)
        #expect(AgentState(reported: nil) == .idle)
        #expect(AgentState(reported: "blocked") == .blocked)
    }

    @Test func labelsInBothLanguages() {
        #expect(AgentState.blocked.label == "Blocked" && AgentState.error.label == "Failed")
        #expect(BlockedKind.question.label == "Waiting for an answer")
        #expect(ServiceError.notFound("Rex.app").description == "Can't find Rex.app")
        Localization.$override.withValue(.zhHans) {
            #expect(AgentState.allCases.map(\.label) == ["空闲", "工作中", "完成", "等你", "出错"])
            #expect(BlockedKind.permission.label == "要授权")
            #expect(ServiceError.notFound("Rex.app").description == "找不到 Rex.app")
        }
    }

    @Test func representativeRecordPrefersUrgentThenRecent() {
        let a = StatusRecord(id: "", state: .working, updatedAt: Date(timeIntervalSince1970: 50))
        let b = StatusRecord(id: "x", state: .blocked, updatedAt: Date(timeIntervalSince1970: 10))
        let c = StatusRecord(id: "y", state: .blocked, updatedAt: Date(timeIntervalSince1970: 20))
        #expect(StatusRecord.representative(of: [a, b, c])?.id == "y")
        #expect(StatusRecord.representative(of: []) == nil)
    }

    @Test func waitFormatting() {
        #expect(formatWait(5) == "5s")
        #expect(formatWait(125) == "2m")
        #expect(formatWait(3600) == "1h")
        #expect(formatWait(3600 + 180) == "1h 3m")
        #expect(formatWait(2 * 86400) == "2d")
    }

    @Test func roundBoundaries() {
        let a = agent("a", .working, since: 0)
        #expect(AgentTransition(agent: a, from: .idle, to: .working, at: .now).startsRound)
        #expect(AgentTransition(agent: a, from: .working, to: .done, at: .now).endsRound)
        #expect(!AgentTransition(agent: a, from: .working, to: .working, at: .now).startsRound)
    }

    @Test func rfc3339WithMicroseconds() throws {
        let d = try #require(RFC3339.parse("2026-12-08T19:49:45.726115-08:00"))
        #expect(abs(d.timeIntervalSince1970 - 1796788185.726) < 0.01)
    }

    @Test func environmentSocketPath() {
        let env = RexsideEnvironment(["REXSIDE_REX_SERVER": "unix:///tmp/a%20b.sock", "REXSIDE_DATA_DIR": "/tmp/d"])
        #expect(env.rexSocketPath == "/tmp/a b.sock")
        #expect(env.dataDirectory.path == "/tmp/d")
    }
}
