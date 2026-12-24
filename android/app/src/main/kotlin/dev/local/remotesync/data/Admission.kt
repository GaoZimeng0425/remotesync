package dev.local.remotesync.data

import dev.local.remotelink.core.NetAddress
import dev.local.remotelink.core.SourcePolicy
import dev.local.remotesync.net.Rejection

/** 谁能连进来（SPEC §3.1）。接收端在请求头阶段问它，换了连接方式立刻按新的判 */
interface Admission {
    fun admits(address: String): Boolean

    /** 不放行时回给对方的 403 */
    val rejection: Rejection
}

/** 一种网的准入：放行哪些来源由 remote-link 里的网说了算，不放行时回的那句话是业务的，从构造参数传进来 */
class NetworkAdmission(private val policy: SourcePolicy, override val rejection: Rejection) : Admission {
    override fun admits(address: String): Boolean = NetAddress.parse(address)?.let(policy::admits) ?: false
}
