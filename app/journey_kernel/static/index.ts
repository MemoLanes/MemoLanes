import { parseUrlHash, createReactiveParams, ReactiveParams } from "./params";
import { FlutterBridge, notifyFlutterReady } from "./flutter-bridge";
import { FlutterBridgeEditor } from "./flutter-bridge-editor";
import { ensurePlatformCompatibility } from "./platform";
import { displayPageMessage } from "./utils";
import { APP_RENDER_MODE } from "./layer-config";
import { MapController } from "./map-controller";
import { GPUInitializationError } from "maplibre-gl";

import "./debug-panel.css";

declare global {
  interface Window {
    SETUP_PENDING: boolean;
    EXTERNAL_PARAMS: {
      [key: string]: any;
      cgi_endpoint?: string;
    };
    trySetup?: () => Promise<void>;
    checkMapData?: () => void;
  }
}

window.SETUP_PENDING = false;
window.EXTERNAL_PARAMS ??= {};
let setupStarted = false;

async function trySetup(): Promise<void> {
  if (setupStarted) return;

  if (Object.keys(window.EXTERNAL_PARAMS).length === 0) {
    window.EXTERNAL_PARAMS = parseUrlHash();
  } else {
    window.EXTERNAL_PARAMS.render ??= APP_RENDER_MODE;
  }

  // Flutter may provide the endpoint after the page loads.
  let params: ReactiveParams;
  try {
    const result = createReactiveParams(window.EXTERNAL_PARAMS);
    if (result === null) return;
    params = result;
    setupStarted = true;
  } catch (error) {
    const errorMessage = error instanceof Error ? error.message : String(error);
    displayPageMessage("Configuration Error", errorMessage);
    notifyFlutterReady();
    return;
  }

  console.log(
    `render: ${params.renderMode}, lng: ${params.lng}, lat: ${params.lat}, zoom: ${params.zoom}`,
  );
  const isEditor = window.EXTERNAL_PARAMS.editor === true;

  let mapController: MapController;
  try {
    mapController = new MapController({
      containerId: "map",
      params,
      DisableAutoRefresh:
        isEditor || window.EXTERNAL_PARAMS.disable_auto_refresh === true,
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

  // Native changes can recover a failed initial request before the first frame.
  window.checkMapData = () =>
    mapController.getTileProvider()?.checkForChanges();
  await mapController.initialize();
  console.log("MapController initialized");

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

  const flutterBridge = new FlutterBridge(mapController);
  flutterBridge.initialize();

  if (isEditor) {
    const flutterBridgeEditor = new FlutterBridgeEditor({
      flutterBridge,
    });
    flutterBridgeEditor.initialize();
  }

  // Initialization can finish before the renderer has displayable content.
  // Keep Flutter's cover until that content reaches a completed map frame.
  await mapController.waitForDisplay();
  notifyFlutterReady();
  flutterBridge.observeMapAttribution();
}

window.trySetup = () => trySetup().catch(console.error);

try {
  ensurePlatformCompatibility();
} catch (error) {
  const errorMessage = error instanceof Error ? error.message : String(error);
  displayPageMessage("Platform Compatibility Error", errorMessage);

  notifyFlutterReady();
  throw error;
}

window.SETUP_PENDING = true;
void window.trySetup();
