package dev.local.remotesync.data

import java.io.IOException

/**
 * 接收方按协议返回的错误：每个都对应一个 HTTP 状态码和一个稳定的错误码（SPEC §3.5）。
 * [message] 是给对方设备上的用户看的说明。
 */
sealed class ProtocolError(val status: Int, val code: String, override val message: String) : Exception(message) {
    data object Unauthorized : ProtocolError(401, "unauthorized", "配对已失效")
    data object ForbiddenNetwork : ProtocolError(403, "forbidden_network", "只接受来自 Tailscale 网络的连接")
    data object Declined : ProtocolError(403, "declined", "对方拒绝了配对")
    data object NotInForeground : ProtocolError(409, "not_in_foreground", "对方需要先打开 RemoteSync")
    data object Busy : ProtocolError(409, "busy", "对方正忙")
    data object PairTimeout : ProtocolError(504, "pair_timeout", "对方没有响应")
    data object TooLarge : ProtocolError(413, "too_large", "内容超过大小上限")
    data object NotFound : ProtocolError(404, "not_found", "接口不存在")

    class BadRequest(detail: String) : ProtocolError(400, "bad_request", "请求无效：$detail")
    class InternalError(detail: String) : ProtocolError(500, "internal", "对方处理失败：$detail")
}

/** 发送方遇到的失败：要么是对方明确拒绝，要么是连接层面没走通 */
sealed class SendFailure(detail: String) : Exception(detail) {
    class Rejected(val status: Int, val code: String?, override val message: String?) :
        SendFailure(message ?: "对方拒绝了请求（HTTP $status）")

    class Transport(val detail: String) : SendFailure(detail)

    /** 配对那头回了，但端口或令牌用不了 */
    class IncompleteReply(val detail: String = "对方返回的配对信息不完整") : SendFailure(detail)
}

object FailureText {
    /** 把任意错误翻成一句给用户看的话 */
    fun describe(error: Throwable): String = when (error) {
        is SendFailure -> describe(error)
        is ProtocolError -> error.message
        else -> transport(error)
    }

    fun describe(failure: SendFailure): String = when (failure) {
        is SendFailure.Rejected -> when (failure.code ?: codeForStatus(failure.status)) {
            "unauthorized" -> "配对已失效，请重新配对"
            "declined" -> "对方拒绝了配对"
            "not_in_foreground" -> "请在对方设备打开 RemoteSync 后重试"
            "busy" -> "对方正忙，稍后再试"
            "pair_timeout" -> "对方没有响应"
            "too_large" -> "内容超过对方的大小上限"
            else -> failure.message?.let { "对方拒绝了请求：$it" } ?: "对方拒绝了请求"
        }
        is SendFailure.Transport -> failure.detail
        is SendFailure.IncompleteReply -> failure.detail
    }

    /** HttpURLConnection 在流式上传时收到 401 不给响应体，只能按状态码认 */
    fun codeForStatus(status: Int): String? = when (status) {
        401 -> "unauthorized"
        413 -> "too_large"
        else -> null
    }

    private fun transport(error: Throwable): String {
        val ioFailure = generateSequence(error) { it.cause }.take(8).any { it is IOException }
        if (ioFailure) {
            return "无法连接到对方设备，请确认对方已打开 RemoteSync 且 Tailscale 在线"
        }
        val detail = error.message?.takeIf { it.isNotBlank() } ?: error.javaClass.simpleName
        return "发送失败：$detail"
    }
}
