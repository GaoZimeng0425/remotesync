package dev.local.remotesync

import org.junit.Assert.assertFalse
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

    /** 一份源码：`net/Http` 这样的键和只留代码的全文 */
    private val sources: List<Pair<String, String>> = root.walkTopDown().filter { it.extension == "kt" }
        .map { it.relativeTo(root).path.removeSuffix(".kt") to code(it.readText()) }.toList()

    private fun mentions(text: String, name: String): Boolean =
        Regex("(?<![A-Za-z0-9_])$name(?![A-Za-z0-9_])").containsMatchIn(text)

    /** 连接层的文件 */
    private val transport = listOf(
        "net/Http", "net/RouteTable", "net/ReceiveServer", "net/HTTPClient", "net/Endpoint", "data/Admission", "data/NetPolicy",
        "data/Tokens",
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

    /** 守卫数的是代码里的提到：字符串和注释里出现的名字不算，字符串模板里的表达式才算。
     * 起因是连接层里的 `"Content-Type"` 撞上了界面主题里的 `object Type`。和 Mac 的 ArchitectureTests 是同一组用例 */
    @Test
    fun itCountsCodeNotStringsOrComments() {
        val notCounted = listOf(
            """val header = "Content-Type"""" to "Type",
            "// 对端 Peer 的令牌" to "Peer",
            "/* 外层 /* Peer */ 还在注释里 */ val count = 1" to "Peer",
            "val text = \"\${take(\"Peer\")}\"" to "Peer",
        )
        // 字符串里的 `//` 不能把同一行后面的代码当注释吞掉；模板里再套字符串、块注释里有奇数个引号、引号当字符字面量，配对也不能错位
        val counted = listOf(
            "val address = \"http://host/\$path\"; val other = \"闲置\"" to "other",
            """val peer = Peer("id", "名字", "host", 1, "token")""" to "Peer",
            "val text = \"\${Peer.bracketed(host)} 和 \$peer\"" to "Peer",
            "val text = \"\${Peer.bracketed(\"host\")}\"" to "Peer",
            "\"\"\"对端 \$peer 和 \${Peer.name}\"\"\"" to "Peer",
            "val quote = '\"'; val peer = Peer(\"a\", \"b\", \"c\", 1, \"d\")" to "Peer",
            "/* 它说 \" */ val peer = Peer(\"a\", \"b\", \"c\", 1, \"d\")" to "Peer",
        )
        for ((source, name) in notCounted) assertFalse(source, mentions(code(source), name))
        for ((source, name) in counted) assertTrue(source, mentions(code(source), name))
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

        /** 扫描到哪一层。字符串分两种，三个引号的原始字符串里没有转义；[Interp] 是模板里还没合上的花括号数 */
        private sealed interface Frame {
            data object Raw : Frame
            data object Escaped : Frame
            data class Interp(val depth: Int) : Frame
        }

        /** 只留代码：注释和字符串的字面部分不算提到，模板里的表达式才算。
         *  引号怎么配对得从头扫一遍才知道，`"${Peer.bracketed("x")}"` 里内层那个引号不是字符串的收尾 */
        private fun code(text: String): String {
            val source = text.toCharArray()
            val out = StringBuilder()
            val stack = ArrayDeque<Frame>()
            var blockComments = 0
            var index = 0
            while (index < source.size) {
                val char = source[index]
                val next = source.getOrNull(index + 1)
                val frame = stack.lastOrNull()
                if (blockComments > 0) {
                    if (char == '/' && next == '*') {
                        blockComments++
                        index += 2
                    } else if (char == '*' && next == '/') {
                        blockComments--
                        index += 2
                    } else {
                        index++
                    }
                } else if (frame is Frame.Interp && char == '}') {
                    if (frame.depth == 1) stack.removeLast() else stack[stack.size - 1] = Frame.Interp(frame.depth - 1)
                    out.append(char)
                    index++
                } else if (frame is Frame.Interp && char == '{') {
                    stack[stack.size - 1] = Frame.Interp(frame.depth + 1)
                    out.append(char)
                    index++
                } else if (frame != null && frame !is Frame.Interp) {
                    // 字符串里。模板的开头进栈，`$名字` 当代码留下，其余丢掉
                    when {
                        char == '$' && next == '{' -> {
                            stack.addLast(Frame.Interp(1))
                            out.append(' ')
                            index += 2
                        }
                        char == '$' && next?.isJavaIdentifierStart() == true -> {
                            var end = index + 1
                            while (end < source.size && source[end].isJavaIdentifierPart()) end++
                            out.append(source, index, end - index)
                            index = end
                        }
                        char == '\\' && frame == Frame.Escaped -> index += 2
                        frame == Frame.Raw && char == '"' && next == '"' && source.getOrNull(index + 2) == '"' -> {
                            stack.removeLast()
                            out.append(' ')
                            index += 3
                        }
                        frame == Frame.Escaped && char == '"' -> {
                            stack.removeLast()
                            out.append(' ')
                            index++
                        }
                        else -> index++
                    }
                } else {
                    // 顶层代码，或者模板里的表达式
                    when {
                        char == '"' && next == '"' && source.getOrNull(index + 2) == '"' -> {
                            stack.addLast(Frame.Raw)
                            out.append(' ')
                            index += 3
                        }
                        char == '"' -> {
                            stack.addLast(Frame.Escaped)
                            out.append(' ')
                            index++
                        }
                        // 字符字面量，里面可能是一个引号
                        char == '\'' -> index += if (next == '\\') 4 else 3
                        char == '/' && next == '/' -> while (index < source.size && source[index] != '\n') index++
                        char == '/' && next == '*' -> {
                            blockComments++
                            index += 2
                        }
                        else -> {
                            out.append(char)
                            index++
                        }
                    }
                }
            }
            return out.toString()
        }
    }
}
