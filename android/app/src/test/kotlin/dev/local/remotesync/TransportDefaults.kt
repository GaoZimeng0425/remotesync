package dev.local.remotesync

import dev.local.remotesync.data.protocolRejections
import dev.local.remotesync.net.RouteTable

/** 测试里不特别指明时，用 RemoteSync 自己的那几种拒绝。产品代码里这个要显式传，连接层不给默认值 */
fun RouteTable.Companion.build(authorize: suspend (String) -> Boolean, register: RouteTable.Builder.() -> Unit): RouteTable.Builder =
    build(authorize, protocolRejections, register)
