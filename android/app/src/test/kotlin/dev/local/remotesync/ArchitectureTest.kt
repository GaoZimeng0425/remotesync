package dev.local.remotesync

import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * 守住连接层的边界（SPEC §4）：连接层只认请求、来源、准入、拒绝和协议自己的词汇，搬进别的项目不用改，
 * 不提到 RemoteSync 的消息、对端和设置。和 Mac 的 ArchitectureTests 是同一组规矩
 */
class ArchitectureTest {
    private val root: File = SOURCES.map(::File).firstOrNull { it.isDirectory }
        ?: error("找不到源码目录 ${SOURCES.joinToString()}，当前目录是 ${File(".").absolutePath}")

    /** 一份源码：`net/Http` 这样的键和全文 */
    private val sources: List<Pair<String, String>> = root.walkTopDown().filter { it.extension == "kt" }
        .map { it.relativeTo(root).path.removeSuffix(".kt") to it.readText() }.toList()

    private fun mentions(text: String, name: String): Boolean =
        Regex("(?<![A-Za-z0-9_])$name(?![A-Za-z0-9_])").containsMatchIn(text)

    /** 连接层的文件 */
    private val transport = listOf(
        "net/Http", "net/RouteTable", "net/ReceiveServer", "net/Endpoint", "data/Admission", "data/NetPolicy", "data/Tokens",
    )

    /** 连接层唯一许用的外部名字：线上的 JSON 配置、错误信封、错误码，和挑网的登记（它只许在 Admission 里，见下面一条） */
    private val outsideAllowed = listOf("Wire", "ErrorResponse", "ProtocolError", "Rejection", "ConnectionMode")

    /** 顶层声明的名字和声明它的文件。缩进的不算，嵌套类型跟着外层的名字走 */
    private val declared: List<Pair<String, String>> =
        sources.flatMap { (file, text) -> DECLARATION.findAll(text).map { it.groupValues[1] to file }.toList() }

    /** 搬得走：连接层的文件提到的东西，要么是连接层自己的，要么是名单上的协议词汇 */
    @Test
    fun theTransportLayerNamesNothingButItselfAndTheProtocol() {
        val leaks = transport.flatMap { file ->
            val text = sources.first { it.first == file }.second
            declared
                .filter { (name, owner) -> owner !in transport && name !in outsideAllowed && mentions(text, name) }
                .map { (name, owner) -> "$file.kt 提到了 $name（$owner.kt）" }
        }
        assertTrue(leaks.joinToString("\n"), leaks.isEmpty())
    }

    /** 连接方式是设置里的东西：它的定义、挑网的登记、存它的地方和选它的界面，只许在这几处出现 */
    private val modeBelongsIn =
        listOf(
            "data/ConnectionMode", "data/Admission", "data/NetworkLink", "data/SettingsStore",
            // 界面模型只是把设置里的连接方式转给设置页，自己不分叉
            "ui/AppViewModel", "ui/SettingsScreen",
        )

    /** 其余还在按连接方式分叉的文件。每清掉一处就从这里删一行，空了就是全部收进了网络的类型 */
    private val stillBranchingOnMode = emptyList<String>()

    private fun filesMentioningTheMode(): List<String> = sources.filter { mentions(it.second, "ConnectionMode") }.map { it.first }

    /** 加一种网不该去改别的文件 */
    @Test
    fun theConnectionModeAppearsOnlyWhereItBelongs() {
        val allowed = modeBelongsIn + stillBranchingOnMode
        val elsewhere = filesMentioningTheMode().filter { it !in allowed }
        assertTrue("这些文件按连接方式分叉，但不在名单里：$elsewhere", elsewhere.isEmpty())
    }

    /** 名单里的每一行都得还在分叉，不然这一行是过期的 */
    @Test
    fun everyListedFileStillBranches() {
        val stale = stillBranchingOnMode.filterNot { it in filesMentioningTheMode() }
        assertTrue("这些文件已经不按连接方式分叉了，从名单里删掉：$stale", stale.isEmpty())
    }

    companion object {
        /** Gradle 跑单测的工作目录是模块目录，从 IDE 跑是工程目录 */
        private val SOURCES = listOf("src/main/kotlin/dev/local/remotesync", "app/src/main/kotlin/dev/local/remotesync")

        private val DECLARATION = Regex(
            "^(?:@[\\w.]+(?:\\([^)]*\\))?\\s+)*" +
                "(?:(?:public|internal|private|abstract|open|sealed|data|enum|inline|value|const|suspend|operator|infix|tailrec|external)\\s+)*" +
                // 函数和属性可以带接收者，名字在接收者后面
                "(?:fun\\s+(?:<[^>]*>\\s+)?(?:[\\w.]*(?:<[^<>]*>)?\\??\\.\\s*)?|(?:val|var)\\s+(?:[\\w.]*\\??\\.\\s*)?|" +
                "(?:class|object|interface|typealias))" +
                "\\s*([A-Za-z_]\\w*)",
            RegexOption.MULTILINE,
        )
    }
}
