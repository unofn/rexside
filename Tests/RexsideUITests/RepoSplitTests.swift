import Foundation
import Testing
@testable import RexsideUI

/// How tall the repo section is (`RepoSplit`): fit the content by default, where the divider was let go
/// once it was dragged.
@Suite struct RepoSplitTests {
    @Test func byDefaultItFitsItsContentUpTo45Percent() {
        #expect(RepoSplit.shown(content: 200, total: 1000, dragged: nil, share: nil) == 200)
        #expect(RepoSplit.shown(content: 800, total: 1000, dragged: nil, share: nil) == 450)
    }

    @Test func draggedItFollowsThePointerAndStaysWhereLetGo() {
        // Also below the end of the repos (space under them), and above it (the repos scroll).
        #expect(RepoSplit.shown(content: 200, total: 1000, dragged: 600, share: nil) == 600)
        #expect(RepoSplit.shown(content: 200, total: 1000, dragged: nil, share: 0.6) == 600)
        #expect(RepoSplit.shown(content: 800, total: 1000, dragged: nil, share: 0.12) == 120)
    }

    @Test func theTabListKeepsSomeRoomAndTheReposAFewPoints() {
        #expect(RepoSplit.shown(content: 2000, total: 1000, dragged: 990, share: nil) == 1000 - RepoSplit.listMin)
        #expect(RepoSplit.shown(content: 800, total: 1000, dragged: 5, share: nil) == RepoSplit.reposMin)
    }
}
