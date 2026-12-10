import Foundation
import RexsideCore

func makeAgent(_ block: String, _ state: AgentState, session: String = "acme-login", kind: BlockedKind? = nil,
               msg: String? = nil, cwd: String? = nil, app: String = "claude") -> Agent {
    Agent(location: BlockLocation(sessionID: "s-\(block)", windowID: "w-\(block)", blockID: block), sessionLabel: session,
          windowLabel: "claude", status: StatusRecord(state: state, kind: kind, app: app, msg: msg, updatedAt: Date(timeIntervalSince1970: 0)),
          since: Date(timeIntervalSince1970: 0), cwd: cwd)
}
