package com.ewaldmire.osmride.ride3d

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.view.WindowManager
import android.widget.FrameLayout
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import com.ewaldmire.osmride.OsmRideApp
import com.ewaldmire.osmride.R
import com.ewaldmire.osmride.ble.BleConnectionState
import kotlinx.coroutines.launch
import org.godotengine.godot.Godot
import org.godotengine.godot.GodotFragment
import org.godotengine.godot.GodotHost
import org.godotengine.godot.plugin.GodotPlugin

/**
 * The 3D ride view (the Godot project in ride3d/, shipped as assets/ride3d.pck) running inside
 * Oath Strong. The app's own Bluetooth trainer and heart-rate connections feed it through
 * [OathStrongPlugin]; a saved ride comes back as a FIT file path in the result Intent
 * ([EXTRA_FIT_PATH], [EXTRA_TITLE]) for the caller to import into ride history.
 *
 * Runs in its own process (see the manifest): Godot supports only one engine instance per
 * process and can't be started again after it shuts down, so each 3D ride gets a fresh process.
 * Bluetooth therefore connects here independently, to the devices saved on the pairing screen.
 */
class Ride3dActivity : FragmentActivity(), GodotHost {

    private var godotFragment: GodotFragment? = null
    private var plugin: OathStrongPlugin? = null

    // latest readings, written by BLE collectors, read by the Godot thread
    @Volatile var power = 0.0
    @Volatile var cadence = 0.0
    @Volatile var heartRate = 0

    private val app get() = application as OsmRideApp

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // Full screen: the ride view's bottom buttons would otherwise sit under the nav bar.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        setContentView(FrameLayout(this).apply { id = R.id.godot_fragment_container })

        val existing = supportFragmentManager.findFragmentById(R.id.godot_fragment_container)
        godotFragment = existing as? GodotFragment ?: GodotFragment().also {
            supportFragmentManager.beginTransaction()
                .replace(R.id.godot_fragment_container, it)
                .commitNowAllowingStateLoss()
        }
        connectSavedDevices()
        collectSamples()
    }

    private fun connectSavedDevices() {
        val prefs = getSharedPreferences("ble_devices", Context.MODE_PRIVATE)
        try {
            if (app.trainerBleManager.connectionState.value == BleConnectionState.DISCONNECTED) {
                prefs.getString("trainer_address", null)?.let { app.trainerBleManager.connect(it) }
            }
            if (app.heartRateBleManager.connectionState.value == BleConnectionState.DISCONNECTED) {
                prefs.getString("hr_address", null)?.let { app.heartRateBleManager.connect(it) }
            }
        } catch (e: SecurityException) {
            // Bluetooth permission not granted yet: ride with the simulated trainer or none
        }
    }

    private fun collectSamples() {
        lifecycleScope.launch {
            app.trainerBleManager.samples.collect { s ->
                s.powerWatts?.let { power = it.toDouble() }
                s.cadenceRpm?.let { cadence = it }
            }
        }
        lifecycleScope.launch {
            app.heartRateBleManager.samples.collect { heartRate = it.bpm }
        }
    }

    fun trainerConnected(): Boolean =
        app.trainerBleManager.connectionState.value == BleConnectionState.CONNECTED

    fun setGrade(percent: Double) = app.trainerBleManager.setSimulatedGrade(percent)

    fun startSimulatedTrainer() = runOnUiThread { app.trainerBleManager.startSimulation() }

    fun stopSimulatedTrainer() = runOnUiThread {
        if (app.trainerBleManager.connectedDeviceName.value == SIMULATED_NAME) {
            app.trainerBleManager.disconnect()
            power = 0.0
            cadence = 0.0
        }
    }

    fun finishWith(fitPath: String?, title: String?) = runOnUiThread {
        if (fitPath != null) {
            setResult(Activity.RESULT_OK, Intent().putExtra(EXTRA_FIT_PATH, fitPath).putExtra(EXTRA_TITLE, title))
        } else {
            setResult(Activity.RESULT_CANCELED)
        }
        finish()
    }

    override fun onDestroy() {
        super.onDestroy()
        if (isFinishing) {
            // Godot can't restart in this process; end it so the next 3D ride starts clean.
            app.trainerBleManager.disconnect()
            app.heartRateBleManager.disconnect()
            android.os.Process.killProcess(android.os.Process.myPid())
        }
    }

    // ---- GodotHost ----

    override fun getActivity(): Activity = this

    override fun getGodot(): Godot? = godotFragment?.godot

    override fun getCommandLine(): MutableList<String> {
        val args = mutableListOf("--main-pack", "res://ride3d.pck")
        // Testing: extra Godot arguments from <external files>/ride3d_args.txt, one per line
        // (e.g. --rendering-driver opengl3 on the emulator, whose Vulkan can't present).
        getExternalFilesDir(null)?.resolve("ride3d_args.txt")?.takeIf { it.isFile }?.let { f ->
            args += f.readLines().map { it.trim() }.filter { it.isNotEmpty() }
        }
        return args
    }

    override fun getHostPlugins(engine: Godot): MutableSet<GodotPlugin> {
        val p = plugin ?: OathStrongPlugin(engine, this).also { plugin = it }
        return mutableSetOf(p)
    }

    override fun onGodotForceQuit(instance: Godot) = finishWith(null, null)

    companion object {
        const val EXTRA_FIT_PATH = "fit_path"
        const val EXTRA_TITLE = "title"

        /** False in builds made without exporting ride3d/ into assets (e.g. plain main builds). */
        fun isAvailable(context: Context): Boolean =
            context.assets.list("")?.contains("ride3d.pck") == true
        private const val SIMULATED_NAME = "Simulated Trainer"
    }
}
