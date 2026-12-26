import Foundation
import GitKit
import WorkspaceCore

/// Git 日志基线：十万提交、五万文件。用法：WorkspaceBench git
/// 只测数据读取，不含界面呈现。
func runGitBench() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-git-bench-\(getpid())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    guard let client = GitClient.system() else { return print("找不到 git") }
    try await client.run(["init", "-q", "-b", "main"], in: root, access: .write)

    var stream = "blob\nmark :1\ndata 2\nx\n\n", side = 0, main = 0
    for index in 0..<100_000 {
        let mark = index + 2, isSide = index % 10 >= 7, message = "提交 \(index)"
        stream += "commit refs/heads/\(isSide ? "side" : "main")\nmark :\(mark)\ncommitter A\(index % 7) <a@x> \(1_500_000_000 + index * 60) +0000\ndata \(message.utf8.count)\n\(message)\n"
        if isSide {
            stream += "from :\(side == 0 ? main : side)\n"
            side = mark
        } else {
            if main != 0 { stream += "from :\(main)\n" }
            if index % 10 == 0, side != 0 { stream += "merge :\(side)\n"; side = 0 }
            main = mark
        }
        if index == 0 { for file in 0..<50_000 { stream += "M 100644 :1 d\(file % 500)/f\(file).txt\n" } }
        stream += "M 100644 :1 e/g\(index % 100).txt\n\n"
    }
    try await client.run(["fast-import", "--quiet"], in: root, access: .write, input: Data(stream.utf8), timeout: .seconds(300))
    try await client.run(["reset", "-q", "--hard"], in: root, access: .write, timeout: .seconds(300))
    let repository = try await GitRepository.open(root, client: client, trusted: true)!

    func measure(_ title: String, _ runs: Int, _ body: () async throws -> Void) async throws {
        var samples: [Double] = []
        for _ in 0..<runs {
            let start = ContinuousClock.now
            try await body()
            samples.append((ContinuousClock.now - start) / .milliseconds(1))
        }
        print(String(format: "\(title)　首次 %.2f ms，中位数 %.2f ms，P95 %.2f ms，最大 %.2f ms（%d 次）",
                     samples[0], percentile(samples, 0.5), percentile(samples, 0.95), samples.max()!, runs))
    }
    func page(_ skip: Int, _ count: Int) async throws {
        let snapshot = try await repository.snapshot()
        var graph = GitGraph()
        let page = try await repository.log(GitLogQuery(), tips: snapshot.tips(.all), skip: skip, count: count)
        precondition(page.count == count)
        for commit in page { _ = graph.append(commit) }
    }
    try await measure("引用与首 100 条日志", 30) { try await page(0, 100) }
    try await measure("引用与首 200 条日志", 30) { try await page(0, 200) }
    try await measure("第 5 万条起的 200 条", 5) { try await page(50_000, 200) }
    try await measure("五万文件的工作树状态", 10) {
        let status = try await repository.status()
        precondition(status.changes.isEmpty && !status.isTruncated && status.branch == "main")
    }
    var query = GitLogQuery()
    query.text = "不存在的内容"
    let tips = try await repository.snapshot().tips(.all)
    try await measure("无匹配的全历史搜索", 3) { _ = try await repository.log(query, tips: tips, skip: 0, count: 200) }
}
