import type { FitBoundsOptions } from "maplibre-gl";
import type { MapController } from "./map-controller";
import { waitForRenderedFrame } from "./display-ready";
import {
  createAchievementRegionOverlay,
  type AchievementRegionFeature,
} from "./achievement-region-overlay";
import type {
  JourneyBounds as MapBounds,
  JourneyBoundsPadding as MapPadding,
} from "./params";

const maskFadeInMs = 240;
const maskFadeOutMs = 160;

export interface AchievementRegionCommand {
  document: number;
  generation: number;
  /** Null when leaving Achievements. A missing feature only clears the mask. */
  revision: number | null;
  regionKey: string | null;
  bounds: MapBounds | null;
  padding: MapPadding;
}

function sameView(a: AchievementRegionCommand, b: AchievementRegionCommand) {
  return (
    a.revision === b.revision &&
    a.regionKey === b.regionKey &&
    a.padding.top === b.padding.top &&
    a.padding.right === b.padding.right &&
    a.padding.bottom === b.padding.bottom &&
    a.padding.left === b.padding.left
  );
}

export function createAchievementRegionController(
  documentId: number,
  mapController: MapController,
  cancelFollow: () => void,
  fitBounds: (
    bounds: MapBounds,
    padding: MapPadding,
    options: FitBoundsOptions,
  ) => void,
) {
  const map = mapController.getMap();
  let lastRegionBounds: MapBounds | null = null;
  let regionTask: Promise<void> | undefined;
  const setRegion = createAchievementRegionOverlay(map);
  let latestGeneration = 0;
  let selection: AchievementRegionCommand | undefined;
  const canvas = map.getCanvas();
  let fittedWidth = 0;
  let fittedHeight = 0;
  const canFit = (padding: MapPadding) =>
    fittedWidth > padding.left + padding.right &&
    fittedHeight > padding.top + padding.bottom;

  const loadRegion = (key: string) => {
    const url = `${window.EXTERNAL_PARAMS.cgi_endpoint}/region?key=${encodeURIComponent(key)}`;
    const task: Promise<void> = fetch(url, { cache: "no-store" })
      .then(async (response) => {
        if (task !== regionTask) return;
        if (!response.ok)
          throw new Error(`Region request failed: ${response.status}`);
        const feature: AchievementRegionFeature = await response.json();
        // A card resize can replace the camera flight without changing the region.
        const settled = () =>
          task !== regionTask ||
          (canFit(selection!.padding) && !map.isMoving());
        if (!settled()) await waitForRenderedFrame(map, settled);
        if (task === regionTask) setRegion(feature, maskFadeInMs);
      })
      .catch((error) => {
        console.error("Loading achievement region failed", key, error);
        if (task === regionTask) regionTask = undefined;
      });
    return task;
  };

  const fit = (padding: MapPadding) => {
    const bounds = lastRegionBounds;
    fittedWidth = canvas.clientWidth;
    fittedHeight = canvas.clientHeight;
    if (!canFit(padding)) return;
    if (!bounds) {
      // Preserve the user's center and zoom on resize or reload.
      mapController.setTemporaryBoundsPadding(padding);
      return;
    }
    // Relative offsets can push the target past the globe's horizon.
    fitBounds(bounds, padding, { absolutePadding: true, linear: true });
  };
  const refitAfterResize = () => {
    if (!selection?.regionKey) return;
    // After resize's moveend, skip sizes already fitted by a newer command.
    queueMicrotask(() => {
      if (
        !selection?.regionKey ||
        (canvas.clientWidth === fittedWidth &&
          canvas.clientHeight === fittedHeight)
      )
        return;
      mapController.cancelCamera({ keepPadding: true });
      fit(selection.padding);
    });
  };
  map.on("resize", refitAfterResize);
  map.once("remove", () => {
    selection = undefined;
    regionTask = undefined;
    map.off("resize", refitAfterResize);
  });

  const leave = () => {
    // A retried clear must not interrupt a journey camera move.
    if (!selection) return;
    cancelFollow();
    mapController.cancelCamera();
    setRegion(null);
    selection = undefined;
    regionTask = undefined;
    lastRegionBounds = null;
  };

  const apply = (command: AchievementRegionCommand) => {
    const { document, generation, revision, regionKey, padding } = command;
    if (document !== documentId || generation <= latestGeneration) {
      return false;
    }
    latestGeneration = generation;
    if (revision === null) {
      leave();
      return true;
    }

    const previous = selection;
    if (!previous && regionKey === null) return true;
    if (previous && sameView(previous, command)) {
      // Retry a failed fetch without undoing a manual pan.
      if (regionKey) regionTask ??= loadRegion(regionKey);
      return true;
    }

    cancelFollow();
    mapController.cancelCamera({ keepPadding: true });
    if (regionKey !== previous?.regionKey) {
      setRegion(null, maskFadeOutMs);
      regionTask = undefined;
    }

    selection = command;
    if (regionKey) {
      regionTask ??= loadRegion(regionKey);
      lastRegionBounds = command.bounds;
      fit(padding);
    } else if (previous?.regionKey === null) {
      // Back clears the mask in place. Only a later resize moves the camera.
      if (lastRegionBounds) fit(padding);
      else map.easeTo({ padding });
    }
    return true;
  };
  return {
    apply,
    userMoved() {
      lastRegionBounds = null;
    },
  };
}
