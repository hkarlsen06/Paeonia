import Foundation
@preconcurrency import Network
@testable import PaeoniaApp

/// Each peer runs CallRelay. The first socket belongs to the caller and the others to the partner.
@MainActor
final class CallLoopbackRoom {
    private let listener: NWListener
    private let answerers: Int
    private var connections = [NWConnection]()
    var connectedDevices: Int { connections.count }
    private(set) var ticket: WidgetLiveTicket?
    private(set) var forwarded = 0
    private(set) var failed = false

    init(answerers: Int = 1) throws {
        self.answerers = answerers
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready:
                    guard let port = self.listener.port,
                          let url = URL(string: "ws://127.0.0.1:\(port.rawValue)/canvas") else {
                        self.failed = true
                        return
                    }
                    self.ticket = WidgetLiveTicket(url: url, ticket: UUID().uuidString)
                case .failed:
                    self.failed = true
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.connect(connection) }
        }
        listener.start(queue: .main)
    }

    func close() {
        listener.cancel()
        for connection in connections { connection.cancel() }
        connections.removeAll()
    }

    private func connect(_ connection: NWConnection) {
        guard connections.count <= answerers else {
            connection.cancel()
            failed = true
            return
        }
        let peers = connections.isEmpty ? 0 : 1
        let id = UUID()
        connections.append(connection)
        connection.start(queue: .main)
        send(#"{"type":"welcome","peers":\#(peers),"id":"\#(id)"}"#, to: connection)
        if peers == 1 {
            send(#"{"type":"joined","id":"\#(id)"}"#, to: connections[0])
        }
        receive(connection, id: id)
    }

    private func receive(_ connection: NWConnection, id: UUID) {
        connection.receiveMessage { [weak self] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self, let index = self.connections.firstIndex(where: { $0 === connection }) else { return }
                let frame = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata
                if self.answerers > 1, index > 0, frame?.opcode == .close {
                    self.connections.remove(at: index).cancel()
                    self.send(#"{"type":"left","id":"\#(id)"}"#, to: self.connections[0])
                    return
                }
                guard error == nil, let data, let text = String(data: data, encoding: .utf8) else {
                    self.failed = true
                    return
                }
                if text == "ping" {
                    self.send("pong", to: connection)
                } else if self.onlySealedSignal(data),
                          let sealed = try? JSONDecoder().decode(CallSealedEnvelope.self, from: data),
                          sealed.call.sealed.hasPrefix("p1.s."), !text.contains("a=fingerprint:"),
                          !text.contains("candidate:"), self.connections.count >= 2 {
                    self.forwarded += 1
                    let partners = index == 0 ? self.connections.dropFirst() : self.connections.prefix(1)
                    for socket in partners { self.send(text, to: socket) }
                } else {
                    self.failed = true
                    return
                }
                self.receive(connection, id: id)
            }
        }
    }

    private func onlySealedSignal(_ data: Data) -> Bool {
        guard let packet = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              packet.count == 1, let call = packet["call"] as? [String: String] else { return false }
        return Set(call.keys) == ["call_id", "sealed"]
    }

    private func send(_ text: String, to connection: NWConnection) {
        let context = NWConnection.ContentContext(
            identifier: UUID().uuidString,
            metadata: [NWProtocolWebSocket.Metadata(opcode: .text)]
        )
        connection.send(content: Data(text.utf8), contentContext: context, isComplete: true, completion: .idempotent)
    }
}
