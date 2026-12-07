package dev.local.remotesync.ui

import android.content.Context
import android.content.Intent
import androidx.core.net.toUri
import android.os.PowerManager
import android.provider.Settings
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.local.remotesync.net.ServerState
import kotlinx.coroutines.launch

@Composable
fun SettingsScreen(viewModel: AppViewModel, onBack: () -> Unit) {
    val context = LocalContext.current
    val settings by viewModel.settings.collectAsStateWithLifecycle()
    val serverState by viewModel.serverState.collectAsStateWithLifecycle()
    var name by rememberSaveable(settings.deviceName) { mutableStateOf(settings.deviceName) }
    var port by rememberSaveable(settings.port) { mutableStateOf(settings.port.toString()) }
    val dirty = name != settings.deviceName || port != settings.port.toString()
    var saveError by remember { mutableStateOf<String?>(null) }
    var saved by remember { mutableStateOf(false) }
    var batteryNotice by remember { mutableStateOf<String?>(null) }
    var showToken by rememberSaveable { mutableStateOf(false) }
    var confirmRegenerate by remember { mutableStateOf(false) }
    var ignoringBattery by remember { mutableStateOf(isIgnoringBatteryOptimizations(context)) }
    val scope = rememberCoroutineScope()
    var cacheNotice by remember { mutableStateOf<String?>(null) }
    var cleaning by remember { mutableStateOf(false) }

    // 从系统的电池设置页回来时重新读一次放行状态
    val lifecycleOwner = LocalLifecycleOwner.current
    DisposableEffect(lifecycleOwner) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) ignoringBattery = isIgnoringBatteryOptimizations(context)
        }
        lifecycleOwner.lifecycle.addObserver(observer)
        onDispose { lifecycleOwner.lifecycle.removeObserver(observer) }
    }

    // 顶栏浮在内容上面，内容从它下面滚过
    GlassScreen(topBar = { haze -> ScreenHeader("设置", Modifier.frosted(haze), onBack = onBack) }) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(padding)
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SectionHeader("本机")
            LabeledField("设备名", name, { name = it })
            LabeledField("接收端口", port, { port = it.filter(Char::isDigit).take(5) }, keyboardType = KeyboardType.Number)
            PrimaryButton(
                "应用",
                enabled = dirty,
                onClick = {
                    saveError = viewModel.applySettings(name, port.toIntOrNull() ?: 0)
                    saved = saveError == null
                },
            )
            saveError?.let { Text(it, style = Type.note, color = Palette.error) }
            // 字段一改，「已保存」就不能再留着：它说的已经不是屏幕上这组值了
            if (saved && !dirty) Text("已保存", style = Type.note, color = Palette.textSecondary)

            SectionHeader("本机地址")
            val addresses = viewModel.ownAddresses()
            if (addresses.isEmpty()) {
                Text(
                    "没有找到 Tailscale 地址。请先打开 Tailscale，连上以后回到这里。",
                    style = Type.note,
                    color = Palette.textSecondary,
                )
            }
            addresses.forEach { CopyRow(it, hint = "对方添加这台设备时填这个") }

            SectionHeader("接收")
            when (val state = serverState) {
                is ServerState.Running -> DotLabel(Palette.ok, "接收中 · 端口 ${state.port}")
                is ServerState.Failed -> {
                    DotLabel(Palette.error, "接收失败")
                    Text(state.message, style = Type.caption, color = Palette.textSecondary)
                }
                ServerState.Stopped -> DotLabel(Palette.textTertiary, "未在接收")
            }
            Text(
                "收到的文件保存在应用自己的目录里，点会话里的文件气泡可以用其他应用打开。",
                style = Type.caption,
                color = Palette.textSecondary,
            )
            Text(
                if (ignoringBattery) "已忽略电池优化，熄屏后也能收到消息。" else "还没有忽略电池优化。熄屏后系统可能杀掉后台，收不到消息。",
                style = Type.note,
                color = Palette.textPrimary,
            )
            if (!ignoringBattery) {
                GlassButton(
                    "请求忽略电池优化",
                    onClick = {
                        val asked = runCatching {
                            context.startActivity(
                                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, "package:${context.packageName}".toUri())
                            )
                        }.isSuccess
                        // 从系统对话框回来时重新读一次状态，用户点了拒绝不能显示成已放行
                        if (!asked) batteryNotice = "这台设备不支持直接申请，请在系统设置里把 RemoteSync 的省电策略改成「无限制」。"
                    },
                )
                batteryNotice?.let { Text(it, style = Type.note, color = Palette.error) }
            }
            Text(
                "小米等系统还要在安全中心里允许 RemoteSync 自启动，否则开机后不会自动开始接收。",
                style = Type.caption,
                color = Palette.textSecondary,
            )

            SectionHeader("存储")
            Text(
                "发出的文件在本机留有一份副本，清理后这些消息不能再点开。收到的文件不受影响。",
                style = Type.caption,
                color = Palette.textSecondary,
            )
            GlassButton("清理缓存", enabled = !cleaning, onClick = {
                scope.launch {
                    cleaning = true
                    cacheNotice = viewModel.cleanCache()
                    cleaning = false
                }
            })
            cacheNotice?.let { Text(it, style = Type.note, color = Palette.textSecondary) }

            SectionHeader("令牌")
            Text(
                "对方发消息时要带上它。重新生成后，已配对的设备都要重新配对。",
                style = Type.caption,
                color = Palette.textSecondary,
            )
            CopyRow(if (showToken) settings.token else "•".repeat(20), copy = settings.token)
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                GlassButton(if (showToken) "隐藏" else "显示", onClick = { showToken = !showToken })
                GlassButton("重新生成", onClick = { confirmRegenerate = true }, danger = true)
            }
        }
    }

    if (confirmRegenerate) {
        ConfirmDialog(
            title = "重新生成令牌？",
            text = "旧令牌立刻作废，已配对的设备都收不到你的消息了，要逐台重新配对。",
            confirmText = "重新生成",
            onConfirm = {
                viewModel.regenerateToken()
                confirmRegenerate = false
            },
            onDismiss = { confirmRegenerate = false },
            confirmDanger = true,
        )
    }
}

private fun isIgnoringBatteryOptimizations(context: Context): Boolean =
    context.getSystemService(PowerManager::class.java)?.isIgnoringBatteryOptimizations(context.packageName) == true
