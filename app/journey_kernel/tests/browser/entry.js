import * as maplibregl from "maplibre-gl";
import init from "../../pkg/journey_kernel.js";
import wasm from "../../pkg/journey_kernel_bg.wasm";
import { checkPolarNavigation } from "./polar-navigation";
import { checkPolarCanvas } from "./polar-canvas";
import { checkPolarDisplay } from "./polar-display";
import { checkInitialBoundsLayout } from "./initial-bounds-layout";
import { checkMapAttribution } from "./map-attribution";
import { checkAchievementRevealPixels } from "./achievement-region-overlay";
import {
  checkAchievementRegionCommands,
  checkAchievementGlobeTransition,
  checkPolarAchievementRegion,
} from "./achievement-region-controller";
async function main() {
  await init({ module_or_path: wasm });
  maplibregl.setWorkerUrl(
    new URL("./maplibre-gl-worker.mjs", location.href).href,
  );
  const check = (condition, message) => {
    if (!condition) throw new Error(message);
  };
  const tests = [
    await checkAchievementGlobeTransition(check),
    ...(await checkPolarNavigation(check)),
    ...(await checkPolarCanvas(check)),
    ...(await checkPolarDisplay(check)),
    await checkInitialBoundsLayout(check),
    await checkMapAttribution(check),
    ...(await checkAchievementRevealPixels(check)),
    await checkAchievementRegionCommands(check),
    await checkPolarAchievementRegion(check),
  ];
  window.renderingResult = { passed: tests.length, tests };
}
main().catch((error) =>
  setTimeout(() => {
    throw error;
  }),
);
