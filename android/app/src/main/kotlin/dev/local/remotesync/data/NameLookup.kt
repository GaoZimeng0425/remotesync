package dev.local.remotesync.data

import dev.local.remotelink.core.HostName
import dev.local.remotelink.core.NetAddress
import java.net.InetAddress
import java.net.UnknownHostException

/** 域名换地址。收消息时按来源地址认对端，手填的又是域名时，发起方要把对方的 IP 一起记下 */
object NameLookup {
    /** 系统解析器给出的全部地址，规范形式。IP 字面量不查 DNS。会阻塞，别在主线程调 */
    @Throws(UnknownHostException::class)
    fun addresses(host: String): List<String> {
        val text = host.trim()
        // 空名字交给解析器，它按约定给出回环地址
        if (text.isEmpty()) throw UnknownHostException("地址是空的")
        if (NetAddress.parse(text) != null) return listOf(HostName.canonical(text))
        return InetAddress.getAllByName(text).mapNotNull { it.hostAddress }.map(HostName::canonical).distinct().sorted()
    }
}
