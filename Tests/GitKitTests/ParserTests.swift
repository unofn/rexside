import Foundation
import Testing
@testable import GitKit
import RexsideCore

@Suite struct GitParsersTests {
    @Test func statusV2() {
        let raw = "# branch.oid 0123456789abcdef\0# branch.head feat/x\0# branch.upstream origin/feat/x\0# branch.ab +3 -1\0"
            + "1 .M N... 100644 100644 100644 aaa bbb src/a.swift\0"
            + "2 R. N... 100644 100644 100644 aaa bbb R100 new name.txt\0old name.txt\0"
            + "u UU N... 100644 100644 100644 100644 a b c conflict.txt\0"
            + "? 新文件.txt\0! build/\0"
        let st = GitParsers.parseStatusV2(Data(raw.utf8))
        #expect(st.oid == "0123456789abcdef" && st.head == "feat/x" && st.upstream == "origin/feat/x")
        #expect(st.ahead == 3 && st.behind == 1)
        #expect(st.entries.map(\.kind) == [.ordinary, .renamed, .unmerged, .untracked, .ignored])
        #expect(st.entries.map(\.shortLine) == [" M src/a.swift", "R  old name.txt -> new name.txt", "UU conflict.txt",
                                               "?? 新文件.txt", "!! build/"])
        let detached = GitParsers.parseStatusV2(Data("# branch.oid (initial)\0# branch.head (detached)\0".utf8))
        #expect(detached.oid == nil && detached.head == nil)
    }

    @Test func worktreeList() {
        let raw = "worktree /r/app\0HEAD aaa\0branch refs/heads/main\0\0"
            + "worktree /r/wt/x\0HEAD bbb\0detached\0locked reason\0\0"
            + "worktree /r/wt/gone\0HEAD ccc\0branch refs/heads/gone\0prunable gitdir file points to non-existent location\0\0"
        let list = GitParsers.parseWorktreeList(Data(raw.utf8))
        #expect(list.map(\.path) == ["/r/app", "/r/wt/x", "/r/wt/gone"])
        #expect(list[0].branch == "main" && list[1].detached && list[1].locked && list[2].prunable)
    }
}
