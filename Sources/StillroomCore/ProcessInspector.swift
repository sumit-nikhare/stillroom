import Darwin
import Foundation

/// Asks the kernel about a process, without starting tools such as `lsof`.
enum ProcessInspector {
    struct Listener: Equatable, CustomStringConvertible {
        let address: String
        let port: UInt16
        var description: String { "\(address):\(port)" }
    }

    /// TCP ports a process is listening on, or nil if it cannot be inspected.
    static func listeners(of pid: pid_t) -> [Listener]? {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return nil }
        // Spare room, in case files are opened between the two calls.
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 64)
        let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, Int32(descriptors.count * MemoryLayout<proc_fdinfo>.stride))
        guard used > 0 else { return nil }
        return descriptors.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride).compactMap { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) else { return nil }
            var info = socket_fdinfo()
            let length = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDSOCKETINFO, &info, length) == length,
                  info.psi.soi_kind == SOCKINFO_TCP, info.psi.soi_proto.pri_tcp.tcpsi_state == TSI_S_LISTEN
            else { return nil }
            return listener(info.psi.soi_proto.pri_tcp.tcpsi_ini)
        }
    }

    private static func listener(_ socket: in_sockinfo) -> Listener {
        let port = UInt16(bigEndian: UInt16(truncatingIfNeeded: socket.insi_lport))
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        if socket.insi_vflag & UInt8(INI_IPV4) != 0 {
            var address = socket.insi_laddr.ina_46.i46a_addr4
            inet_ntop(AF_INET, &address, &text, socklen_t(text.count))
        } else {
            var address = socket.insi_laddr.ina_6
            inet_ntop(AF_INET6, &address, &text, socklen_t(text.count))
        }
        return Listener(address: String(cString: text), port: port)
    }

    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout<proc_bsdinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, length) == length ? pid_t(info.pbi_ppid) : nil
    }

    /// A loopback port nothing is using: `preferred` if possible, otherwise one the system picks.
    static func freeLoopbackPort(preferring preferred: UInt16) -> UInt16? { bindOnce(preferred) ?? bindOnce(0) }

    private static func bindOnce(_ port: UInt16) -> UInt16? {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr(LoopbackEndpoint.host)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, length) == 0 && getsockname(descriptor, $0, &length) == 0
            }
        } ? UInt16(bigEndian: address.sin_port) : nil
    }
}
