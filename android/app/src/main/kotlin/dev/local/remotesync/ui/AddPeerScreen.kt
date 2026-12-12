package dev.local.remotesync.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.QrCodeScanner
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.local.remotesync.data.AddressInput
import dev.local.remotesync.data.ConnectionMode
import dev.local.remotesync.data.LocalConfig

@Composable
fun AddPeerScreen(
    viewModel: AppViewModel,
    onBack: () -> Unit,
    onScan: () -> Unit,
    scannedHost: String?,
    scannedPort: Int?,
    scannedName: String?,
) {
    var host by rememberSaveable { mutableStateOf(scannedHost ?: "") }
    var port by rememberSaveable { mutableStateOf(scannedPort?.toString() ?: LocalConfig.DEFAULT_PORT.toString()) }
    val connectionMode by viewModel.connectionMode.collectAsStateWithLifecycle()
    val error by viewModel.pairingFailure.collectAsStateWithLifecycle()
    val busy by viewModel.pairingInProgress.collectAsStateWithLifecycle()
    var autoPaired by rememberSaveable { mutableStateOf(false) }

    // 扫到的码直接发起配对，不再让人点一次按钮
    LaunchedEffect(scannedHost, scannedPort) {
        val host = scannedHost
        val port = scannedPort
        if (host != null && port != null && !autoPaired) {
            autoPaired = true
            viewModel.pair(host, port)
        }
    }

    // 顶栏浮在内容上面，内容从它下面滚过
    GlassScreen(topBar = { haze -> ScreenHeader("添加设备", Modifier.frosted(haze), onBack = onBack) }) { padding ->
        Column(
            Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState())
                .padding(padding)
                .padding(horizontal = 20.dp)
                .padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            PrimaryButton(
                "扫码配对",
                onScan,
                Modifier.fillMaxWidth(),
                enabled = !busy,
                leading = { tint ->
                    Icon(Icons.Outlined.QrCodeScanner, contentDescription = null, tint = tint, modifier = Modifier.size(18.dp))
                },
            )
            Text(
                scannedName?.let { "扫到的是「$it」。对方需要先打开 RemoteSync。" }
                    ?: "扫 Mac 上「添加设备」里的二维码。对方需要先打开 RemoteSync。",
                style = Type.caption,
                color = Palette.textSecondary,
            )
            SectionHeader("或手动输入")
            Text(
                if (connectionMode == ConnectionMode.Feilian) {
                    "填对方 RemoteSync 设置里显示的「本机地址」，是对方在飞连里的地址。"
                } else {
                    "填对方 RemoteSync 设置里显示的「本机地址」，可以是 MagicDNS 名或 Tailscale IP。"
                },
                style = Type.note,
                color = Palette.textSecondary,
            )
            LabeledField("地址", host, { host = it }, placeholder = "xiaomi-pad.tail1234.ts.net", enabled = !busy)
            LabeledField(
                "端口",
                port,
                { port = it.filter(Char::isDigit).take(5) },
                keyboardType = KeyboardType.Number,
                enabled = !busy,
            )
            error?.let { Text(it, style = Type.note, color = Palette.error) }
            PrimaryButton(
                if (busy) "等待对方确认…" else "发起配对",
                { viewModel.pair(host, port.toIntOrNull() ?: 0) },
                Modifier.fillMaxWidth(),
                enabled = !busy && AddressInput.problem(host, port.toIntOrNull() ?: 0) == null,
                leading = { tint ->
                    if (busy) CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp, color = tint)
                },
            )
            Text(
                "对方会弹出确认框，点「同意」后配对完成，最多等 60 秒。对方要先打开 RemoteSync 并在前台。",
                style = Type.caption,
                color = Palette.textSecondary,
            )
        }
    }
}
