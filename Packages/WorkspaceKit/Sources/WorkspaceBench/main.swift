import AppKit
import Darwin
import TerminalKit

// 无窗口基线：真实 PTY → 解析 → 终端缓冲区。不含屏幕呈现，呈现延迟需在真机窗口中测量。
// 用法：WorkspaceBench [吞吐量 MiB，默认 32]，或 WorkspaceBench git / reader / mixed / tabs / memory / idle / startup

@MainActor func pump(_ seconds: Double, until done: () -> Bool = { false }) {
    let end = Date(timeIntervalSinceNow: seconds)
    while !done(), Date() < end { RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002)) }
}

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

func footprintMiB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : .nan
}

func percentile(_ values: [Double], _ p: Double) -> Double {
    values.sorted()[min(values.count - 1, Int(Double(values.count) * p))]
}

@MainActor func run() {
    let mebibytes = CommandLine.arguments.dropFirst().first.flatMap(Int.init) ?? 32
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("workspace-bench-\(getpid())")
    defer { try? FileManager.default.removeItem(at: file) }
    var block = ""
    for index in 0..<400 { block += "\u{1b}[3\(index % 8)m[\(index)] 混合输出 mixed ANSI output 中文宽字符 0123456789\u{1b}[0m\r\n" }
    let unit = Data(block.utf8), copies = mebibytes * 1_048_576 / unit.count
    FileManager.default.createFile(atPath: file.path, contents: nil)
    let handle = try! FileHandle(forWritingTo: file)
    for _ in 0..<copies { handle.write(unit) }
    try! handle.close()

    print("baseline_footprint_mib", String(format: "%.1f", footprintMiB()))
    let first = TerminalSession(), second = TerminalSession()

    let start = Date()
    first.launch(LaunchSpec(executable: "/bin/cat", arguments: [file.path]))
    pump(60) { !first.isRunning }
    let elapsed = Date().timeIntervalSince(start)
    print("throughput_mib_s", String(format: "%.1f", Double(copies * unit.count) / 1_048_576 / elapsed))
    print("after_throughput_footprint_mib", String(format: "%.1f", footprintMiB()))

    // 回显往返：写入 PTY 到缓冲区出现回显。
    second.launch(LaunchSpec(executable: "/bin/cat"))
    pump(0.3)
    var samples: [Double] = []
    for index in 0..<200 {
        let marker = "m\(index)x", begin = DispatchTime.now().uptimeNanoseconds
        second.send(marker)
        while !second.text.contains(marker) { usleep(100) }
        samples.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6)
        second.send("\n")
        pump(0.004)
    }
    print("echo_to_buffer_ms_p50", String(format: "%.2f", percentile(samples, 0.5)))
    print("echo_to_buffer_ms_p95", String(format: "%.2f", percentile(samples, 0.95)))

    first.launch(.loginShell(directory: nil))
    pump(3)
    let cpu = cpuSeconds()
    // 只等待事件。用 pump 轮询会把测量自身的唤醒计入空闲开销。
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 20))
    print("idle_cpu_percent_two_terminals", String(format: "%.3f", (cpuSeconds() - cpu) / 20 * 100))
    print("idle_footprint_mib", String(format: "%.1f", footprintMiB()))

    var finished = false
    Task { await first.close(); await second.close(); finished = true }
    pump(5) { finished }
}

// 写入文件时也逐行输出，便于在运行中检查进程。
setvbuf(stdout, nil, _IOLBF, 0)
let options = Array(CommandLine.arguments.dropFirst())
switch options.first {
case "git": try await runGitBench()
case "reader": await runReaderBench()
case "mixed": try await runMixedBench(seconds: options.dropFirst().first.flatMap(Int.init) ?? 60)
case "memory":
    drawsBitmaps = false
    try await runMixedBench(seconds: 12)
case "idle": try await runIdleBench(seconds: options.dropFirst().first.flatMap(Int.init) ?? 300)
case "tabs": try await runTabsBench()
case "startup": try runStartupBench()
case "startup-child": try await runStartupChild()
case "emit": emitSequence(options[1], seconds: Int(options[2])!)
default: run()
}
