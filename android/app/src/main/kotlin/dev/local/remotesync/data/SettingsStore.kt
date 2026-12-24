package dev.local.remotesync.data

import android.content.Context
import android.os.Build
import android.provider.Settings
import androidx.core.content.edit
import dev.local.remotelink.core.AccessToken
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** 本机的设备名、接收端口和令牌，存在 SharedPreferences 里 */
class SettingsStore(context: Context) : LocalConfigSource {
    private val context = context.applicationContext
    private val preferences = this.context.getSharedPreferences(PREFERENCES, Context.MODE_PRIVATE)
    private val state = MutableStateFlow(load())
    private val screenshots = MutableStateFlow(preferences.getBoolean(KEY_SCREENSHOTS_ALLOWED, false))
    private val enterToSendState = MutableStateFlow(preferences.getBoolean(KEY_ENTER_TO_SEND, true))
    private val connectionModeState = MutableStateFlow(ConnectionMode.fromStored(preferences.getString(KEY_CONNECTION_MODE, null)))

    override val config: LocalConfig get() = state.value

    val configFlow: StateFlow<LocalConfig> = state.asStateFlow()

    /** 「允许已配对的设备取这台设备的截图」，默认关 */
    val screenshotsAllowed: StateFlow<Boolean> = screenshots.asStateFlow()

    /** 「回车发送」，默认开 */
    val enterToSend: StateFlow<Boolean> = enterToSendState.asStateFlow()

    /** 「连接方式」，默认 Tailscale（SPEC §5.5） */
    val connectionMode: StateFlow<ConnectionMode> = connectionModeState.asStateFlow()

    /** 设备名为空或端口不在 1 到 65535 之间时不保存，返回 false */
    fun update(edit: (LocalConfig) -> LocalConfig): Boolean {
        val next = edit(state.value).let { it.copy(deviceName = it.deviceName.trim()) }
        if (next.deviceName.isEmpty() || next.port !in 1..65535) return false
        preferences.edit {
            putString(KEY_DEVICE_NAME, next.deviceName)
            putInt(KEY_PORT, next.port)
            putString(KEY_TOKEN, next.token)
        }
        state.value = next
        return true
    }

    /** 旧令牌全部作废：已配对的设备必须重新配对 */
    fun regenerateToken() {
        update { it.copy(token = AccessToken.generate()) }
    }

    fun setScreenshotsAllowed(allowed: Boolean) {
        preferences.edit { putBoolean(KEY_SCREENSHOTS_ALLOWED, allowed) }
        screenshots.value = allowed
    }

    fun setEnterToSend(allowed: Boolean) {
        preferences.edit { putBoolean(KEY_ENTER_TO_SEND, allowed) }
        enterToSendState.value = allowed
    }

    fun setConnectionMode(mode: ConnectionMode) {
        preferences.edit { putString(KEY_CONNECTION_MODE, mode.storedValue) }
        connectionModeState.value = mode
    }

    private fun load(): LocalConfig {
        val token = preferences.getString(KEY_TOKEN, null) ?: AccessToken.generate().also { generated ->
            preferences.edit { putString(KEY_TOKEN, generated) }
        }
        return LocalConfig(
            deviceName = preferences.getString(KEY_DEVICE_NAME, null) ?: defaultDeviceName(),
            port = preferences.getInt(KEY_PORT, LocalConfig.DEFAULT_PORT).takeIf { it in 1..65535 }
                ?: LocalConfig.DEFAULT_PORT,
            token = token,
        )
    }

    private fun defaultDeviceName(): String {
        val userFacing = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            Settings.Global.getString(this.context.contentResolver, Settings.Global.DEVICE_NAME)
        } else {
            null
        }
        return userFacing?.takeIf { it.isNotBlank() } ?: Build.MODEL
    }

    companion object {
        private const val PREFERENCES = "settings"
        private const val KEY_DEVICE_NAME = "device_name"
        private const val KEY_PORT = "port"
        private const val KEY_TOKEN = "token"
        private const val KEY_SCREENSHOTS_ALLOWED = "screenshots_allowed"
        private const val KEY_ENTER_TO_SEND = "enter_to_send"
        private const val KEY_CONNECTION_MODE = "connection_mode"
    }
}
