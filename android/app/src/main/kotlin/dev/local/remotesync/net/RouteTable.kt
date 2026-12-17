package dev.local.remotesync.net

import dev.local.remotesync.data.Admission
import dev.local.remotesync.data.ProtocolError
import dev.local.remotesync.data.TailscaleNetwork
import kotlinx.coroutines.CancellationException

/** 处理器拿到的一定是过了关的请求：来源放行了，要令牌的验过令牌 */
typealias RouteHandler = suspend (Request, Remote) -> Response

/**
 * 连接层的路由表（SPEC §4）：业务把自己的端点登记进来，服务器收请求体和分派都只看这张表。
 * 它不认识消息，只认识请求、来源和处理器。建好以后不再变，[Builder] 里登记完再 [Builder.build]
 */
class RouteTable private constructor(
    private val routes: List<Route>,
    private val authorize: suspend (String) -> Boolean,
    /** 连接层自己会回的那几种拒绝，由业务给 */
    val failures: Rejections,
) {
    /** 请求体的收法。服务器在请求头阶段就按它决定怎么收 */
    enum class BodyShape {
        /** 没有请求体 */
        EMPTY,
        /** 整个读进内存，超过上限回 413 */
        SMALL,
        /** 边到边写进临时文件，超过上限回 413 */
        UPLOAD,
    }

    class Route(
        val method: String,
        /** 路径模板，`{名字}` 顶一段，取出来的值按名字交给处理器 */
        val path: String,
        val requiresToken: Boolean,
        val body: BodyShape,
        val handler: RouteHandler,
    )

    class Builder(val authorize: suspend (String) -> Boolean, val failures: Rejections) {
        private val routes = mutableListOf<Route>()

        /** 登记一个端点。同一个方法加路径登记了多次，后登记的盖掉先登记的 */
        fun route(
            method: String,
            path: String,
            requiresToken: Boolean = true,
            body: BodyShape = BodyShape.EMPTY,
            handler: RouteHandler,
        ): Builder {
            routes.removeAll { it.method == method && it.path == path }
            routes += Route(method, path, requiresToken, body, handler)
            return this
        }

        fun route(endpoint: Endpoint, handler: RouteHandler): Builder =
            route(endpoint.method, endpoint.path, endpoint.requiresToken, endpoint.body, handler)

        fun build(): RouteTable = RouteTable(routes.toList(), authorize, failures)
    }

    /** 服务器在请求头阶段问的：这个请求体怎么收。没登记的端点是 null，照没有请求体收，分派时回 404 */
    fun shape(method: String, path: String): BodyShape? = find(method, path)?.first?.body

    /** 服务器在请求头阶段验令牌用的那一次，和分派前用的是同一个判法 */
    suspend fun accepts(token: String?): Boolean = authorize(token ?: "")

    /** 分派（SPEC §3.2、§3.5）：准入、令牌、分派、把拒绝翻成响应，都只在这里做一次 */
    suspend fun handle(request: Request, admission: Admission = TailscaleNetwork): Response {
        val source = request.remoteAddress
        if (source == null || !admission.admits(source)) return Response.error(admission.rejection)
        val remote = Remote(source, request.headers["x-remotesync-from"])
        val (route, parameters) = find(request.method, request.path) ?: return Response.error(failures.notFound)
        return try {
            if (route.requiresToken && !accepts(request.bearerToken)) return Response.error(failures.unauthorized)
            route.handler(Request(request.method, request.path, request.headers, request.body, request.upload, source, parameters), remote)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            Response.error(failure as? Rejection ?: failures.internalError("处理请求时出错"))
        }
    }

    /** 这个请求打到了哪条路由。方法或路径对不上是 null，模板里的每一段按名字取出来 */
    private fun find(method: String, path: String): Pair<Route, Map<String, String>>? {
        val segments = path.split('/')
        for (route in routes) {
            if (route.method != method) continue
            val pattern = route.path.split('/')
            if (pattern.size != segments.size) continue
            val parameters = mutableMapOf<String, String>()
            var matched = true
            for (index in pattern.indices) {
                val piece = pattern[index]
                if (piece.length > 2 && piece.startsWith('{') && piece.endsWith('}')) {
                    parameters[piece.substring(1, piece.length - 1)] = segments[index]
                } else if (piece != segments[index]) {
                    matched = false
                    break
                }
            }
            if (matched) return route to parameters
        }
        return null
    }

    companion object {
        fun build(authorize: suspend (String) -> Boolean, failures: Rejections, register: Builder.() -> Unit): Builder =
            Builder(authorize, failures).apply(register)
    }
}
