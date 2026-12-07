package dev.local.remotesync.ui

import android.Manifest
import android.content.pm.PackageManager
import android.util.Size
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.camera.core.CameraSelector
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.view.PreviewView
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LocalLifecycleOwner
import dev.local.remotesync.data.PairCode
import dev.local.remotesync.data.PairCodeReader
import dev.local.remotesync.data.PairCodeScan
import dev.local.remotesync.net.QrDecode
import dev.local.remotesync.net.YPlane
import java.util.concurrent.Executors
import kotlin.math.min

/** 扫码配对（SPEC §3.6）：扫 Mac「添加设备」里的二维码，扫到就发起配对 */
@Composable
fun ScanPairScreen(onBack: () -> Unit, onScanned: (PairCode) -> Unit) {
    val context = LocalContext.current
    val mainExecutor = remember { ContextCompat.getMainExecutor(context) }
    var granted by remember {
        mutableStateOf(
            ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
                PackageManager.PERMISSION_GRANTED,
        )
    }
    val permissionLauncher =
        rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it }
    LaunchedEffect(Unit) {
        if (!granted) permissionLauncher.launch(Manifest.permission.CAMERA)
    }

    var notice by remember { mutableStateOf<String?>(null) }
    var matched by remember { mutableStateOf(false) }
    var cameraFailed by remember { mutableStateOf(false) }

    fun handleScanned(text: String) {
        if (matched) return
        when (val result = PairCodeReader.read(text)) {
            is PairCodeScan.Scanned -> {
                matched = true
                onScanned(result.code)
            }
            PairCodeScan.NotPairCode -> notice = "这不是 RemoteSync 的配对码"
            PairCodeScan.NewerVersion -> notice = "配对码来自更新版本的 RemoteSync，请先升级这一端"
        }
    }

    // 顶栏浮在取景画面上面，画面从它下面透出来
    GlassScreen(topBar = { haze -> ScreenHeader("扫码配对", Modifier.frosted(haze), onBack = onBack) }) { padding ->
        Box(Modifier.fillMaxSize()) {
            when {
                !granted -> ScanBlocked(
                    Modifier.padding(padding),
                    "需要相机权限才能扫码。可以在「添加设备」里手动输入地址。",
                    "返回手动输入",
                    onBack,
                )
                cameraFailed -> ScanBlocked(
                    Modifier.padding(padding),
                    "这台设备打不开相机，请在「添加设备」里手动输入地址。",
                    "返回",
                    onBack,
                )
                else -> {
                    CameraView(
                        onText = { text -> mainExecutor.execute { handleScanned(text) } },
                        onUnavailable = { cameraFailed = true },
                    )
                    ScanFrame(notice, Modifier.align(Alignment.Center))
                }
            }
        }
    }
}

@Composable
private fun ScanBlocked(modifier: Modifier, message: String, action: String, onBack: () -> Unit) {
    EmptyState(message, modifier, action = { GlassButton(action, onBack) })
}

/** 取景框居中方框四角描边，框下是提示与最新的判定结果 */
@Composable
private fun ScanFrame(notice: String?, modifier: Modifier = Modifier) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally) {
        Canvas(Modifier.fillMaxWidth().padding(horizontal = 40.dp).height(280.dp)) {
            val side = min(size.width, size.height)
            val left = (size.width - side) / 2
            val top = (size.height - side) / 2
            val right = left + side
            val bottom = top + side
            val arm = side * 0.14f
            val stroke = 3.dp.toPx()
            fun corner(x: Float, y: Float, dx: Float, dy: Float) {
                drawLine(Palette.textPrimary, Offset(x, y), Offset(x + dx * arm, y), strokeWidth = stroke)
                drawLine(Palette.textPrimary, Offset(x, y), Offset(x, y + dy * arm), strokeWidth = stroke)
            }
            corner(left, top, 1f, 1f)
            corner(right, top, -1f, 1f)
            corner(left, bottom, 1f, -1f)
            corner(right, bottom, -1f, -1f)
        }
        Text(
            "对准 Mac 上「添加设备」里的二维码",
            style = Type.note,
            color = Palette.textPrimary,
            textAlign = TextAlign.Center,
            modifier = Modifier.padding(top = 16.dp),
        )
        notice?.let {
            Text(
                it,
                style = Type.caption,
                color = Palette.error,
                textAlign = TextAlign.Center,
                modifier = Modifier.padding(top = 12.dp),
            )
        }
    }
}

/** 相机绑定失败不能崩，改由 onUnavailable 换成提示 */
@Composable
private fun CameraView(onText: (String) -> Unit, onUnavailable: () -> Unit) {
    val context = LocalContext.current
    val lifecycleOwner = LocalLifecycleOwner.current
    val executor = remember { Executors.newSingleThreadExecutor() }
    var provider by remember { mutableStateOf<ProcessCameraProvider?>(null) }
    DisposableEffect(Unit) {
        onDispose {
            provider?.unbindAll()
            executor.shutdown()
        }
    }
    AndroidView(
        modifier = Modifier.fillMaxSize(),
        factory = { ctx ->
            PreviewView(ctx).also { view ->
                val future = ProcessCameraProvider.getInstance(ctx)
                future.addListener({
                    try {
                        val cameraProvider = future.get()
                        provider = cameraProvider
                        val preview = Preview.Builder().build()
                            .also { it.setSurfaceProvider(view.surfaceProvider) }
                        val analysis = ImageAnalysis.Builder()
                            .setResolutionSelector(
                                ResolutionSelector.Builder()
                                    .setResolutionStrategy(
                                        ResolutionStrategy(
                                            Size(1280, 720),
                                            ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                                        ),
                                    )
                                    .build(),
                            )
                            .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                            .build()
                        analysis.setAnalyzer(executor, QrAnalyzer(onText))
                        cameraProvider.unbindAll()
                        cameraProvider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, preview, analysis)
                    } catch (_: Exception) {
                        onUnavailable()
                    }
                }, ContextCompat.getMainExecutor(ctx))
            }
        },
    )
}

/** 帧分析：Y 平面提取 → 按 rotationDegrees 顺时针旋正 → zxing 解码 */
private class QrAnalyzer(private val onText: (String) -> Unit) : ImageAnalysis.Analyzer {

    override fun analyze(image: ImageProxy) {
        try {
            val plane = image.planes.firstOrNull() ?: return
            val data = ByteArray(plane.rowStride * image.height)
            // 末行没有行尾填充，buffer 只含到最后一行有效字节为止，缺的尾部不参与解码
            plane.buffer.get(data, 0, plane.buffer.remaining())
            val y = YPlane(data, image.width, image.height, plane.rowStride)
            QrDecode.decode(QrDecode.rotateCw(y, image.imageInfo.rotationDegrees))?.let(onText)
        } finally {
            image.close()
        }
    }
}
