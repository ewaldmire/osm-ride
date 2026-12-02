package com.ewaldmire.osmride.ride3d

import org.godotengine.godot.Godot
import org.godotengine.godot.plugin.GodotPlugin
import org.godotengine.godot.plugin.UsedByGodot

/**
 * What the 3D ride view (GDScript) can ask of the app. GDScript finds it with
 * Engine.get_singleton("OathStrong"); method names must match exactly (no snake_case mapping).
 * See ride3d/scripts/host_trainer.gd and main.gd.
 */
class OathStrongPlugin(godot: Godot, private val host: Ride3dActivity) : GodotPlugin(godot) {

    override fun getPluginName() = "OathStrong"

    /** [connected (1/0), power W, cadence rpm, heart rate bpm (0 = none)] */
    @UsedByGodot
    fun trainerData(): DoubleArray = doubleArrayOf(
        if (host.trainerConnected()) 1.0 else 0.0,
        host.power,
        host.cadence,
        host.heartRate.toDouble(),
    )

    /** Road grade in percent, for smart trainers in simulation mode. */
    @UsedByGodot
    fun setGrade(percent: Double) = host.setGrade(percent)

    @UsedByGodot
    fun startSimulatedTrainer() = host.startSimulatedTrainer()

    @UsedByGodot
    fun stopSimulatedTrainer() = host.stopSimulatedTrainer()

    /** The ride was saved as a FIT file at [path]: import it and return to the app. */
    @UsedByGodot
    fun rideFinished(path: String, title: String) = host.finishWith(path, title)

    /** Leave without saving. */
    @UsedByGodot
    fun closeRide() = host.finishWith(null, null)
}
