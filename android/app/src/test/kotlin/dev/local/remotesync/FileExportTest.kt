package dev.local.remotesync

import dev.local.remotesync.data.ExportTarget
import dev.local.remotesync.data.exportFile
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.OutputStream

class FileExportTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val payload = ByteArray(300_000) { (it % 251).toByte() }

    /** 写出去的字节，和对它做过的每一步 */
    private class Recipient(
        private val fillsUpAfter: Int? = null,
        private val cannotFinish: Boolean = false,
        private val cannotAbort: Boolean = false,
    ) : ExportTarget {
        val received = ByteArrayOutputStream()
        val steps = mutableListOf<String>()

        override fun open(): OutputStream = object : OutputStream() {
            override fun write(value: Int) {
                if (fillsUpAfter != null && received.size() >= fillsUpAfter) throw IOException("所选的位置写不进去了")
                received.write(value)
            }

            override fun close() {
                steps += "close"
            }
        }

        override fun finish() {
            steps += "finish"
            if (cannotFinish) throw IOException("相册没记住这个文件")
        }

        override fun abort() {
            steps += "abort"
            if (cannotAbort) throw IOException("撤不掉")
        }
    }

    private fun source(): File = folder.newFile("收到的文件.bin").apply { writeBytes(payload) }

    private fun expectFailure(message: String, block: () -> Unit) {
        try {
            block()
            fail("没存成却没抛出异常")
        } catch (broken: IOException) {
            assertEquals(message, broken.message)
        }
    }

    @Test
    fun `整个文件原样写过去，流关了才收尾`() {
        val target = Recipient()
        exportFile(source(), target)
        assertArrayEquals(payload, target.received.toByteArray())
        assertEquals(listOf("close", "finish"), target.steps)
    }

    @Test
    fun `写到一半断了，撤掉写了一半的，异常照样抛出去`() {
        val target = Recipient(fillsUpAfter = 100_000)
        expectFailure("所选的位置写不进去了") { exportFile(source(), target) }
        assertEquals(listOf("close", "abort"), target.steps)
        assertTrue(target.received.size() < payload.size)
    }

    @Test
    fun `文件已经不在了，刚建的位置也撤掉`() {
        val target = Recipient()
        try {
            exportFile(File(folder.root, "不在了.bin"), target)
            fail("文件不在了，应当抛出异常")
        } catch (missing: FileNotFoundException) {
            assertTrue(missing.message!!.contains("不在了.bin"))
        }
        assertEquals(1, target.steps.count { it == "abort" })
        assertFalse("finish" in target.steps)
    }

    @Test
    fun `收尾出错也算没存成，照样撤掉`() {
        val target = Recipient(cannotFinish = true)
        expectFailure("相册没记住这个文件") { exportFile(source(), target) }
        assertEquals(listOf("close", "finish", "abort"), target.steps)
    }

    @Test
    fun `撤不掉也不挡着，报的还是原来那次失败`() {
        val target = Recipient(fillsUpAfter = 10, cannotAbort = true)
        expectFailure("所选的位置写不进去了") { exportFile(source(), target) }
        assertEquals(listOf("close", "abort"), target.steps)
    }

    @Test
    fun `位置打不开也算没存成，刚建的位置照样撤掉`() {
        var aborted = 0
        var finished = false
        val nowhere = object : ExportTarget {
            override fun open(): OutputStream? = null

            override fun finish() {
                finished = true
            }

            override fun abort() {
                aborted++
            }
        }
        expectFailure("打不开要写入的位置") { exportFile(source(), nowhere) }
        assertEquals(1, aborted)
        assertFalse(finished)
    }
}
