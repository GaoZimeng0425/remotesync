package dev.local.remotesync.data

import java.io.IOException
import java.net.SocketTimeoutException
import java.net.UnknownHostException

/** 处理器抛出的、要按状态码回给对方的拒绝（SPEC §3.5）。连接层只认这一个，错误码由业务定义 */
interface Rejection {
    val status: Int
    val code: String
    val message: String
}

/**
 * 接收方按协议返回的错误：每个都对应一个 HTTP 状态码和一个稳定的错误码（SPEC §3.5）。
 * [message] 是给对方设备上的用户看的说明。
 */
sealed class ProtocolError(
    override val status: Int,
    override val code: String,
    override val message: String,
) : Exception(message), Rejection {
    data object Unauthorized : ProtocolError(401, "unauthorized", "配对已失效")

    /** 说明由准入的那种网给（SPEC §5.1） */
    class ForbiddenNetwork(message: String) : ProtocolError(403, "forbidden_network", message)
    data object Declined : ProtocolError(403, "declined", "对方拒绝了配对")
    data object NotInForeground : ProtocolError(409, "not_in_foreground", "对方需要先打开 RemoteSync")
    data object Busy : ProtocolError(409, "busy", "对方正忙")
    data object PairTimeout : ProtocolError(504, "pair_timeout", "对方没有响应")
    data object TooLarge : ProtocolError(413, "too_large", "内容超过大小上限")
    data object NotFound : ProtocolError(404, "not_found", "接口不存在")
    data object ScreenshotsOff : ProtocolError(403, "screenshots_off", "这台设备没有允许取截图")

    class BadRequest(detail: String) : ProtocolError(400, "bad_request", "请求无效：$detail")
    class InternalError(detail: String) : ProtocolError(500, "internal", "对方处理失败：$detail")
}

/** 发送方遇到的失败：要么是对方明确拒绝，要么是连接层面没走通 */
sealed class SendFailure(detail: String) : Exception(detail) {
    class Rejected(val status: Int, val code: String?, override val message: String?) :
        SendFailure(message ?: "对方拒绝了请求（HTTP $status）")

    /** 原因已经说清楚了的连接失败 */
    class Transport(val detail: String) : SendFailure(detail)

    /** 连不上对方。说法要看这台设备连没连上 Tailscale，所以留着底层那一次异常，翻成话的时候再判 */
    class Unreachable(override val cause: IOException) : SendFailure("没能连上对方设备")

    /** 配对那头回了，但端口或令牌用不了 */
    class IncompleteReply(val detail: String = "对方返回的配对信息不完整") : SendFailure(detail)
}

object FailureText {
    /**
     * 把任意错误翻成一句给用户看的话。[host] 是对端记的地址。[mode] 是本机当前的连接方式，
     * [connected] 是这台设备在这个方式下连没连上，null 表示没看。
     * Tailscale 方式下每一句和从前逐字一样（SPEC §5.1）
     */
    fun describe(
        error: Throwable,
        host: String? = null,
        connected: Boolean? = null,
        mode: ConnectionMode = ConnectionMode.Tailscale,
    ): String = when (error) {
        is SendFailure -> describe(error, host, connected, mode)
        is ProtocolError -> error.message
        else -> transport(error, host, connected, mode)
    }

    fun describe(
        failure: SendFailure,
        host: String? = null,
        connected: Boolean? = null,
        mode: ConnectionMode = ConnectionMode.Tailscale,
    ): String = when (failure) {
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
        is SendFailure.Unreachable -> transport(failure.cause, host, connected, mode)
        is SendFailure.IncompleteReply -> failure.detail
    }

    /** HttpURLConnection 在流式上传时收到 401 不给响应体，只能按状态码认 */
    fun codeForStatus(status: Int): String? = when (status) {
        401 -> "unauthorized"
        413 -> "too_large"
        else -> null
    }

    /** 网络名夹在中文句子里的写法：Tailscale 前后带空格，飞连不带 */
    private fun ConnectionMode.inlineName(): String = when (this) {
        ConnectionMode.Tailscale -> " Tailscale "
        ConnectionMode.Feilian -> "飞连"
    }

    /** 连接层面没走通。能确切分清的三件事说清楚：这台设备没连上、对方的名字解析不了、等回话等超时。其余的不猜 */
    private fun transport(error: Throwable, host: String?, connected: Boolean?, mode: ConnectionMode): String {
        val chain = generateSequence(error) { it.cause }.take(8).toList()
        if (connected == false) {
            return when (mode) {
                ConnectionMode.Tailscale -> "这台设备没有连上 Tailscale。请先打开 Tailscale 再重试"
                ConnectionMode.Feilian -> "这台设备没有连上飞连。请先连上飞连再重试"
            }
        }
        if (chain.any { it is UnknownHostException }) {
            val name = host?.let { "「$it」" }.orEmpty()
            return "解析不了对方的名字$name。请确认这台设备的${mode.inlineName()}已连接，再检查地址有没有填对"
        }
        if (chain.any { it is SocketTimeoutException }) return "等待对方设备响应超时，请确认对方已打开 RemoteSync 且${mode.inlineName()}在线"
        if (chain.any { it is IOException }) return "无法连接到对方设备，请确认对方已打开 RemoteSync 且${mode.inlineName()}在线"
        val detail = error.message?.takeIf { it.isNotBlank() } ?: error.javaClass.simpleName
        return "发送失败：$detail"
    }
}
