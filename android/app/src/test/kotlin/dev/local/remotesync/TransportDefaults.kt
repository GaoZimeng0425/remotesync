package dev.local.remotesync

import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.network
import dev.local.remotesync.data.protocolRejections
import dev.local.remotesync.net.Request
import dev.local.remotesync.net.Response
import dev.local.remotesync.net.RouteTable

/** 测试里不特别指明时，用 RemoteSync 自己的那几种拒绝和 Tailscale 的网段。产品代码里这两样都显式传，连接层不给默认值 */
fun RouteTable.Companion.build(authorize: suspend (String) -> Boolean, register: RouteTable.Builder.() -> Unit): RouteTable.Builder =
    build(authorize, protocolRejections, register)

suspend fun RouteTable.handle(request: Request): Response = handle(request, ConnectionMode.Tailscale.network)
