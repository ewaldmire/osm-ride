package com.ewaldmire.osmride.ui.ridehub

import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import android.app.Activity
import android.content.Intent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Button
import androidx.compose.material3.ElevatedCard
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.ewaldmire.osmride.OsmRideApp
import com.ewaldmire.osmride.ride.FitFileImporter
import com.ewaldmire.osmride.ride3d.Ride3dActivity
import kotlinx.coroutines.launch
import java.io.File
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.viewmodel.compose.viewModel
import com.ewaldmire.osmride.ui.routes.RoutesListContent
import com.ewaldmire.osmride.ui.routes.RoutesListViewModel

/**
 * Route planning: create a route in-app or import a GPX file, then tap one to start riding.
 * Completed-activity history used to share this screen behind a Routes/History tab switcher, but
 * moved to Profile's Activities feed (see ActivitiesScreen.kt) once outdoor .fit imports could be
 * any activity type, not just cycling - "Ride" is now just about riding, not reviewing the past.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun RideHubScreen(
    onRouteSelected: (String) -> Unit,
    onCreateRoute: () -> Unit,
    onEditRoute: (routeId: String, showDerivedHint: Boolean) -> Unit,
    routesViewModel: RoutesListViewModel = viewModel(),
) {
    val context = LocalContext.current
    val importError by routesViewModel.importError.collectAsState()
    val snackbarHostState = remember { SnackbarHostState() }

    val importLauncher = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri: Uri? ->
        if (uri != null) {
            routesViewModel.importGpx(uri, queryDisplayName(uri, context))
        }
    }

    // 3D ride view (ride3d/, Godot): a saved ride comes back as a FIT file to import
    val scope = rememberCoroutineScope()
    val ride3dLauncher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val path = result.data?.getStringExtra(Ride3dActivity.EXTRA_FIT_PATH)
        if (result.resultCode == Activity.RESULT_OK && path != null) {
            val title = result.data?.getStringExtra(Ride3dActivity.EXTRA_TITLE)
            scope.launch {
                val app = context.applicationContext as OsmRideApp
                val err = FitFileImporter.importFitFile(app, Uri.fromFile(File(path)), title)
                snackbarHostState.showSnackbar(err ?: "3D ride saved to your activities")
            }
        }
    }
    fun open3d() {
        // The 3D view runs in its own process and connects to the saved trainer/HR strap
        // itself; release them here so the devices accept that connection.
        val app = context.applicationContext as OsmRideApp
        if (app.currentRideEngine == null) {
            app.trainerBleManager.disconnect()
            app.heartRateBleManager.disconnect()
        }
        ride3dLauncher.launch(Intent(context, Ride3dActivity::class.java))
    }

    LaunchedEffect(importError) {
        importError?.let {
            snackbarHostState.showSnackbar(it)
            routesViewModel.clearImportError()
        }
    }

    Scaffold(
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text("Ride")
                        Text(
                            "Create a route or import a GPX file, then tap it to start riding",
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                },
                actions = {
                    // Text actions, not icon-only - a bare icon pair reads as "hard to tell what
                    // they do" (confirmed by the user) without a label.
                    TextButton(onClick = onCreateRoute) { Text("Create") }
                    TextButton(onClick = { importLauncher.launch(arrayOf("*/*")) }) { Text("Import") }
                },
            )
        },
        snackbarHost = { SnackbarHost(snackbarHostState) { Snackbar(it) } },
    ) { padding ->
        Column(Modifier.padding(padding)) {
            if (remember { Ride3dActivity.isAvailable(context) }) ElevatedCard(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
                Row(Modifier.padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text("3D ride", style = MaterialTheme.typography.titleMedium)
                        Text(
                            "Ride a 3D world, alone or with others on your zoffline server",
                            style = MaterialTheme.typography.bodySmall,
                        )
                    }
                    Button(onClick = { open3d() }) { Text("Open") }
                }
            }
            RideHubRoutes(routesViewModel, snackbarHostState, onRouteSelected, onEditRoute)
        }
    }
}

@Composable
private fun RideHubRoutes(
    routesViewModel: RoutesListViewModel,
    snackbarHostState: SnackbarHostState,
    onRouteSelected: (String) -> Unit,
    onEditRoute: (routeId: String, showDerivedHint: Boolean) -> Unit,
) {
    run {
        RoutesListContent(
            padding = PaddingValues(0.dp),
            viewModel = routesViewModel,
            snackbarHostState = snackbarHostState,
            onRouteSelected = onRouteSelected,
            onEditRoute = onEditRoute,
        )
    }
}

private fun queryDisplayName(uri: Uri, context: android.content.Context): String? {
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
        val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
        if (index >= 0 && cursor.moveToFirst()) {
            return cursor.getString(index)?.substringBeforeLast(".")
        }
    }
    return null
}
