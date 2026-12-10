/**
 * Main Entry Point - Application Initialization and Module Coordination
 *
 * This module serves as the application's entry point and coordinator:
 * - WASM module initialization
 * - Platform compatibility checks
 * - Parameter parsing and validation
 * - Module instantiation and wiring (MapController, DebugPanel, FlutterBridge)
 * - Window exports for Flutter communication
 *
 * Map-centric logic has been moved to MapController for better separation of concerns.
 */

import init from "../pkg/journey_kernel.js";
import { parseUrlHash, createReactiveParams, ReactiveParams } from "./params";
import { FlutterBridge, notifyFlutterReady } from "./flutter-bridge";
import { FlutterBridgeEditor } from "./flutter-bridge-editor";
import { ensurePlatformCompatibility } from "./platform";
import { displayPageMessage } from "./utils";
import { MapController } from "./map-controller";
import { GPUInitializationError } from "maplibre-gl";

import "./debug-panel.css";

// ============================================================================
// Window Interface Extensions
// ============================================================================

declare global {
  interface Window {
    SETUP_PENDING: boolean;
    EXTERNAL_PARAMS: {
      [key: string]: any;
      cgi_endpoint?: string;
    };
    trySetup?: () => Promise<void>;
  }
}

// Initialize window properties for external communication
window.SETUP_PENDING = false;
window.EXTERNAL_PARAMS = {};

// ============================================================================
// Main Setup Function
// ============================================================================

/**
 * Main setup function that initializes all application components
 * This function orchestrates the initialization of:
 * 1. Parameter parsing and validation
 * 2. MapController (handles map, layers, tile provider)
 * 3. DebugPanel (optional, when debug mode enabled)
 * 4. FlutterBridge (handles Flutter-WebView communication)
 */
let _setupDone = false;

async function trySetup(): Promise<void> {
  if (_setupDone) {
    console.log("Already initialized, skipping trySetup");
    return;
  }

  // Parse URL hash if EXTERNAL_PARAMS is empty
  if (Object.keys(window.EXTERNAL_PARAMS).length === 0) {
    window.EXTERNAL_PARAMS = parseUrlHash();
  }

  // Create ReactiveParams from external parameters
  // Returns null if cgi_endpoint is not available yet (waiting for Flutter)
  // Throws error for other validation failures
  let params: ReactiveParams;
  try {
    const result = createReactiveParams(window.EXTERNAL_PARAMS);
    if (result === null) {
      // No cgi_endpoint yet, stop setting up and wait for next setup call
      return;
    }
    params = result;
  } catch (error) {
    // Display error message for validation failures
    const errorMessage = error instanceof Error ? error.message : String(error);
    displayPageMessage("Configuration Error", errorMessage);
    notifyFlutterReady();
    return;
  }

  console.log(
    `render: ${params.renderMode}, lng: ${params.lng}, lat: ${params.lat}, zoom: ${params.zoom}`,
  );
  // Editor-specific bridge (used by journey track editor)
  const isEditor = window.EXTERNAL_PARAMS.editor === true;

  // Create and initialize MapController
  // MapController handles: map instance, tile provider, layers, style management
  let mapController: MapController;
  try {
    mapController = new MapController({
      containerId: "map",
      params,
      DisableAutoRefresh: isEditor,
      attributionLabel: window.EXTERNAL_PARAMS.attribution_label,
      zoomInOnTapDragUp: window.EXTERNAL_PARAMS.zoom_in_on_tap_drag_up === true,
    });
  } catch (error) {
    if (!(error instanceof GPUInitializationError)) throw error;

    console.error("Map GPU initialization failed", error);
    displayPageMessage("Map Initialization Error", error.message);
    // Release Flutter's loading cover so the error is visible in the WebView.
    notifyFlutterReady();
    return;
  }

  await mapController.initialize();
  console.log("MapController initialized");

  // Initialize debug tooling (only when debug mode is enabled)
  if (params.debug) {
    const [{ DebugPanel }, { default: VConsole }] = await Promise.all([
      import("./debug-panel"),
      import("vconsole"),
    ]);
    const vConsole = new VConsole();
    vConsole.setOption("log.maxLogNumber", 5000);
    vConsole.setSwitchPosition(20, 500);

    const debugPanel = new DebugPanel(mapController.getMap(), params);
    debugPanel.initialize();
  }

  // Initialize FlutterBridge for Flutter-WebView communication
  // FlutterBridge manages location marker, refreshMapData, and other window methods for Flutter
  const flutterBridge = new FlutterBridge(mapController);
  flutterBridge.initialize();

  if (isEditor) {
    const flutterBridgeEditor = new FlutterBridgeEditor({
      flutterBridge,
    });
    flutterBridgeEditor.initialize();
  }

  _setupDone = true;

  // Initialization can finish before the renderer has displayable content.
  // Keep Flutter's cover until that content reaches a completed map frame.
  await mapController.waitForDisplay();
  notifyFlutterReady();
  flutterBridge.observeMapAttribution();
}

// Export trySetup to window for Flutter to call
window.trySetup = trySetup;

// ============================================================================
// Application Bootstrap
// ============================================================================

// Check platform compatibility before initializing
try {
  ensurePlatformCompatibility();
} catch (error) {
  // Display error message on the webpage
  const errorMessage = error instanceof Error ? error.message : String(error);
  displayPageMessage("Platform Compatibility Error", errorMessage);

  // Notify Flutter even on error so app can handle the error state
  notifyFlutterReady();
  throw error;
}

// Initialize WASM module and start setup
init()
  .then(() => {
    console.log("WASM module initialized");

    trySetup().catch(console.error);

    window.SETUP_PENDING = true;
  })
  .catch(console.error);
