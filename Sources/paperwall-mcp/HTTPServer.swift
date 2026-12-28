// Serves the read-only tools at http://127.0.0.1:<port>/mcp for AI apps that connect by address.
// Every request needs the access key. The port is only reachable from this Mac.
// The NIO adapter follows the HTTP server example in the MCP Swift SDK.
import Foundation
import MCP
@preconcurrency import NIOCore
@preconcurrency import NIOHTTP1
@preconcurrency import NIOPosix
import PaperwallCore

func serveHTTP(_ library: Library, port: Int) async throws {
    _ = try library.accessKey()
    let transport = StatelessHTTPServerTransport(validators: [
        OriginValidator.localhost(port: port),
        AcceptHeaderValidator(mode: .requiresJSON),
        ContentTypeValidator(),
        ProtocolVersionValidator(),
    ])
    try await makeServer(library, access: .readOnly).start(transport: transport)
    let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup(numberOfThreads: 2))
        .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
        .childChannelInitializer { channel in
            channel.pipeline.configureHTTPServerPipeline().flatMap {
                channel.pipeline.addHandler(HTTPHandler(transport: transport, library: library))
            }
        }
        .bind(host: "127.0.0.1", port: port).get()
    print("ready")
    fflush(stdout)
    try await channel.closeFuture.get()
}

/// Turns NIO requests into `HTTPRequest`s and writes the responses back.
private final class HTTPHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private static let maxBodySize = 1 << 20
    private let transport: StatelessHTTPServerTransport
    private let library: Library
    private var head: HTTPRequestHead?
    private var body = ByteBuffer()
    private var tooLarge = false
    private var task: Task<Void, Never>?

    init(transport: StatelessHTTPServerTransport, library: Library) {
        self.transport = transport
        self.library = library
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let received):
            head = received
            body.clear()
            tooLarge = false
        case .body(var chunk):
            if tooLarge || body.readableBytes + chunk.readableBytes > Self.maxBodySize {
                tooLarge = true
                body.clear()
            } else { body.writeBuffer(&chunk) }
        case .end:
            guard let head else { return }
            let bytes = body.getBytes(at: body.readerIndex, length: body.readableBytes) ?? []
            let path = String(head.uri.split(separator: "?").first ?? "")
            let request = HTTPRequest(
                method: head.method.rawValue, headerFields: Array(head.headers), body: bytes.isEmpty ? nil : Data(bytes), path: path)
            let (large, keys) = (tooLarge, head.headers["Authorization"])
            nonisolated(unsafe) let context = context
            task = Task {
                let response: HTTPResponse = if !self.allows(keys) {
                    .error(statusCode: 401, .invalidRequest("Missing or wrong access key"))
                } else if path != "/mcp" {
                    .error(statusCode: 404, .invalidRequest("Not Found"))
                } else if large {
                    .error(statusCode: 413, .invalidRequest("Request body too large"))
                } else {
                    await self.transport.handleRequest(request)
                }
                await self.write(response, version: head.version, context: context)
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        task?.cancel()
        context.fireChannelInactive()
    }

    /// Reads the key each time, so making a new one shuts out old clients at once.
    private func allows(_ headers: [String]) -> Bool {
        guard headers.count == 1, let key = try? library.accessKey() else { return false }
        let (given, expected) = (Array(headers[0].utf8), Array("Bearer \(key)".utf8))
        guard given.count == expected.count else { return false }
        return zip(given, expected).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private func write(_ response: HTTPResponse, version: HTTPVersion, context: ChannelHandlerContext) async {
        nonisolated(unsafe) let context = context
        let head = HTTPResponseHead(
            version: version, status: HTTPResponseStatus(statusCode: response.statusCode),
            headers: HTTPHeaders(response.headers.map { ($0.key, $0.value) }))
        let send: @Sendable (HTTPServerResponsePart) async throws -> Void = { part in
            try await context.eventLoop.flatSubmit { context.writeAndFlush(self.wrapOutboundOut(part)) }.get()
        }
        do {
            try await send(.head(head))
            switch response.body {
            case .empty: break
            case .data(let data): try await send(.body(.byteBuffer(ByteBuffer(bytes: data))))
            case .stream(let events):
                for try await chunk in events { try await send(.body(.byteBuffer(ByteBuffer(bytes: chunk)))) }
            }
        } catch {}  // The client went away; end the response.
        context.eventLoop.execute { context.writeAndFlush(self.wrapOutboundOut(.end(nil)), promise: nil) }
    }
}
