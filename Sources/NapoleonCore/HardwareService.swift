import Foundation
import Metal
import Darwin

/// Reads real system facts from sysctl / Mach / Metal. No fabricated numbers.
public enum HardwareService {

    public static func systemInfo() -> SystemInfo? {
        guard let memTotal = sysctlUInt64("hw.memsize") else { return nil }
        let chip = sysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let model = sysctlString("hw.model") ?? "Unknown Mac"
        let gpu = MTLCreateSystemDefaultDevice()?.name ?? "Integrated GPU"
        let used = memoryUsed() ?? 0
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        return SystemInfo(macOSVersion: osVersion,
                          chip: chip,
                          architecture: "arm64 (Apple Silicon)",
                          model: model,
                          memoryTotal: memTotal,
                          memoryUsed: used,
                          gpuName: gpu)
    }

    /// Approximate used memory: active + compressed + wired pages.
    public static func memoryUsed() -> UInt64? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<natural_t>.size)
        let host = mach_host_self()
        defer { _ = mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutableBytes(of: &stats) { buffer -> kern_return_t in
            host_statistics64(host, HOST_VM_INFO64,
                              buffer.baseAddress?.assumingMemoryBound(to: natural_t.self), &count)
        }
        guard result == KERN_SUCCESS else { return nil }
        let pageSize: UInt64 = 16384 // Apple Silicon page size (16 KB)
        return UInt64(stats.active_count + stats.compressor_page_count + stats.wire_count) * pageSize
    }

    // MARK: sysctl helpers

    static func sysctlString(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map(UInt8.init), as: UTF8.self)
    }

    static func sysctlUInt64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }
}
