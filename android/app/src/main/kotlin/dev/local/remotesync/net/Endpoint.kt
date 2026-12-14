package dev.local.remotesync.net

/**
 * RemoteSync 的端点（SPEC §3.2）。方法、路径、要不要令牌、请求体长什么样，每个端点只在这里写一次：
 * 接收端拿它登记路由，发送端拿它拼请求
 */
enum class Endpoint(
    val method: String,
    /** 带参数的路径写成模板，`{id}` 顶一段 */
    val path: String,
    /** 配对还没换来令牌，是唯一不要令牌的端点（SPEC §3.1） */
    val requiresToken: Boolean = true,
    val body: RouteTable.BodyShape = RouteTable.BodyShape.EMPTY,
) {
    INFO("GET", "/v1/info"),
    PAIR("POST", "/v1/pair", requiresToken = false, body = RouteTable.BodyShape.SMALL),
    MESSAGES("POST", "/v1/messages", body = RouteTable.BodyShape.SMALL),
    FILES("POST", "/v1/files", body = RouteTable.BodyShape.UPLOAD),
    SCREENSHOTS("GET", "/v1/screenshots"),
    SCREENSHOT_THUMBNAIL("GET", "/v1/screenshots/{id}/thumbnail"),
    SCREENSHOT_FETCH("POST", "/v1/screenshots/{id}/fetch");

    /** 把模板里的 `{id}` 换成真值。没有参数的端点原样返回 */
    fun pathOf(id: String): String = path.replace("{id}", id)

    companion object {
        /** 文字消息体的上限，1 MiB（SPEC §3.4） */
        const val TEXT_LIMIT = 1 shl 20
    }
}
