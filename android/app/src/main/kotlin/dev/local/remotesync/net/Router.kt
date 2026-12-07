package dev.local.remotesync.net

import dev.local.remotesync.data.FileMeta
import dev.local.remotesync.data.Ids
import dev.local.remotesync.data.NetPolicy
import dev.local.remotesync.data.PairRequest
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.TextPayload
import dev.local.remotesync.data.Wire
import kotlinx.serialization.SerializationException
import kotlin.coroutines.cancellation.CancellationException

/** 协议端点路由（SPEC §3.2）。与连接层无关，可以直接用构造的请求做单测。 */
object Router {
    const val textLimit = 1 shl 20
    const val infoPath = "/v1/info"
    const val pairPath = "/v1/pair"
    const val messagesPath = "/v1/messages"
    const val filesPath = "/v1/files"

    suspend fun handle(request: Request, receiver: Receiver, textLimit: Int = Router.textLimit): Response {
        val remote = request.remoteAddress?.takeIf(NetPolicy::isAllowed)
            ?: return Response.error(ProtocolError.ForbiddenNetwork)
        return try {
            when {
                request.method == "GET" && request.path == infoPath -> {
                    authorize(request, receiver)
                    Response.json(Wire.encode(receiver.info()))
                }

                request.method == "POST" && request.path == pairPath ->
                    Response.json(Wire.encode(receiver.pair(decodeBody<PairRequest>(request, textLimit), remote)))

                request.method == "POST" && request.path == messagesPath -> {
                    authorize(request, receiver)
                    val payload = decodeBody<TextPayload>(request, textLimit)
                    if (!Ids.isUuid(payload.id)) throw ProtocolError.BadRequest("内容无法解析")
                    Response.json(Wire.encode(receiver.receiveText(payload, remote)))
                }

                request.method == "POST" && request.path == filesPath -> {
                    authorize(request, receiver)
                    val temporary = request.upload ?: throw ProtocolError.BadRequest("缺少文件内容")
                    val meta = FileMeta.fromHeader(request.headers["x-remotesync-meta"] ?: "")
                    Response.json(Wire.encode(receiver.receiveFile(meta, temporary, remote)))
                }

                else -> throw ProtocolError.NotFound
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: ProtocolError) {
            Response.error(error)
        } catch (broken: SerializationException) {
            Response.error(ProtocolError.BadRequest("内容无法解析"))
        } catch (failure: Exception) {
            Response.error(ProtocolError.InternalError("处理请求时出错"))
        }
    }

    private fun authorize(request: Request, receiver: Receiver) {
        val token = request.bearerToken ?: throw ProtocolError.Unauthorized
        if (!receiver.authorize(token)) throw ProtocolError.Unauthorized
    }

    private inline fun <reified T> decodeBody(request: Request, textLimit: Int): T {
        val body = request.body ?: throw ProtocolError.BadRequest("缺少请求内容")
        if (body.size > textLimit) throw ProtocolError.TooLarge
        return Wire.decode(body)
    }
}
