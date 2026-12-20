/**
 * Flutter Bridge Module
 * Manages all communication between WebView and Flutter
 *
 * This module now uses ReactiveParams for parameter updates.
 * When properties like renderMode are set on params,
 * the registered hooks in index.ts automatically handle the side effects
 * (e.g., switching layers, refreshing tile data).
 */

import * as maplibregl from "maplibre-gl";
import { MapController } from "./map-controller";
import { LocationFollowController } from "./location-follow-controller";
import { MAX_MAP_ZOOM } from "./layer-config";
import { observeSingleMapTap } from "./single-map-tap";
import { createAchievementRegionOverlay } from "./achievement-region-overlay";

interface MapBounds {
  west: number;
  south: number;
  east: number;
  north: number;
}

interface MapPadding {
  top: number;
  right: number;
  bottom: number;
  left: number;
}

interface MapView {
  lng: number;
  lat: number;
  zoom: number;
}

const maskFadeInMs = 240;
const maskFadeOutMs = 160;

interface AchievementRegionCommand {
  document: number;
  generation: number;
  /** Null when leaving Achievements. A missing feature only clears the mask. */
  revision: number | null;
  featureGeoJson: string | null;
  bounds: MapBounds | null;
  padding: MapPadding;
}

// Type definitions for Flutter message channels
interface FlutterMessageChannel {
  postMessage: (message: string) => void;
}

// Declare window extensions for Flutter channels
declare global {
  interface Window {
    readyForDisplay?: FlutterMessageChannel;
    onMapMoved?: FlutterMessageChannel;
    onMapTap?: FlutterMessageChannel;
    setMapTapEnabled?: (enabled: boolean) => void;
    applyAchievementRegionCommand?: (
      command: AchievementRegionCommand,
    ) => false | { document: number; generation: number };
    onMapViewChanged?: FlutterMessageChannel;
    onMapZoomChanged?: FlutterMessageChannel;
    onMapAttributionChanged?: FlutterMessageChannel;
    trySetup?: () => Promise<void>;
    updateLocationMarker?: (
      lng: number,
      lat: number,
      show?: boolean,
      flyto?: boolean,
    ) => void;
    getCurrentMapView?: () => string;
    captureMapScreenshot?: (waitForCamera?: boolean) => Promise<string>;
    getMapAttribution?: () => string | null;
    refreshMapData?: () => Promise<boolean | null>;
    flyToBounds?: (bounds: MapBounds, padding: MapPadding) => void;
    flyToView?: (view: MapView) => void;
  }
}

export class FlutterBridge {
  private mapController: MapController;
  private map: maplibregl.Map;
  private locationMarker: maplibregl.Marker;
  private locationFollowController: LocationFollowController;
  private lastRegionBounds: MapBounds | null = null;
  private regionFade?: Promise<void>;

  constructor(mapController: MapController) {
    this.mapController = mapController;
    this.map = mapController.getMap();

    // Create location marker element
    const el = document.createElement("div");
    el.className = "location-marker";

    // Create the marker (not added to map until updateLocationMarker is called)
    this.locationMarker = new maplibregl.Marker({
      element: el,
    });
    this.locationFollowController = new LocationFollowController(this.map, {
      camera: this.mapController,
    });
  }

  /**
   * Notify Flutter that the map has been moved by user
   */
  notifyMapMoved(): void {
    // Resizing the list must not undo a manual pan or zoom.
    this.lastRegionBounds = null;
    if (window.onMapMoved) {
      window.onMapMoved.postMessage("");
    }
  }

  private getMapAttribution(): string | null {
    // MapLibre has already collected and sanitized the visible source credits.
    const credits = this.map
      .getContainer()
      .querySelector(
        ".maplibregl-ctrl-attrib:not(.maplibregl-attrib-empty) .maplibregl-ctrl-attrib-inner",
      );
    if (!credits?.textContent?.trim()) return null;

    // Preserve links for Flutter's Markdown dialog; treat other content as text.
    const escapeText = (text: string) =>
      text.replace(/[!-/:-@\[-`{-~]/g, "\\$&");
    const toMarkdown = (node: Node): string => {
      if (node.nodeType === Node.TEXT_NODE) {
        return escapeText(node.textContent ?? "");
      }
      if (node instanceof HTMLBRElement) return "\n";
      if (node instanceof HTMLAnchorElement) {
        const label = escapeText(node.textContent ?? "");
        if (node.protocol !== "https:" && node.protocol !== "http:") {
          return label;
        }
        const href = node.href
          .replace(/[<>\\\s]/g, encodeURIComponent)
          .replace(/&/g, "&amp;");
        return `[${label}](<${href}>)`;
      }
      return Array.from(node.childNodes, toMarkdown).join("");
    };
    return toMarkdown(credits);
  }

  observeMapAttribution(): void {
    const channel = window.onMapAttributionChanged;
    const control = this.map
      .getContainer()
      .querySelector(".maplibregl-ctrl-attrib");
    if (!channel || !control) return;

    let available = false;
    const update = () => {
      const next = Boolean(this.getMapAttribution()?.trim());
      if (next === available) return;
      available = next;
      channel.postMessage(String(next));
    };
    const observer = new MutationObserver(update);
    observer.observe(control, {
      attributes: true,
      attributeFilter: ["class"],
      childList: true,
      subtree: true,
    });
    this.map.once("remove", () => observer.disconnect());
    update();
  }

  /**
   * Get the underlying map instance
   */
  getMap(): maplibregl.Map {
    return this.map;
  }

  /**
   * Notify Flutter that the map view has changed
   */
  notifyMapViewChanged = (() => {
    let lastPushedMapView: string | undefined;

    return () => {
      if (!window.onMapViewChanged) return;

      // The idle event is already coalesced. Two quick moves can have
      // separate final positions, and a reload needs the latest one.
      const center = this.map.getCenter();
      const payload = {
        lng: Number(center.lng.toFixed(6)),
        lat: Number(center.lat.toFixed(6)),
        zoom: Number(this.map.getZoom().toFixed(2)),
        bearing: Number(this.map.getBearing().toFixed(2)),
        pitch: Number(this.map.getPitch().toFixed(2)),
      };

      const json = JSON.stringify(payload);

      if (json === lastPushedMapView) return;

      window.onMapViewChanged.postMessage(json);
      lastPushedMapView = json;
    };
  })();

  /**
   * Setup all map event listeners that notify Flutter
   */
  setupMapEventListeners(): void {
    // Notify Flutter when user drags the map
    this.map.on("dragstart", () => {
      this.locationFollowController.cancel();
      this.notifyMapMoved();
    });

    // Notify Flutter when user zooms the map
    this.map.on("zoomstart", (event) => {
      const fromUser =
        event.originalEvent && event.originalEvent.type !== "resize";
      if (fromUser) {
        this.locationFollowController.cancel();
        this.notifyMapMoved();
      }
    });

    // Notify Flutter when map view changed
    this.map.on("idle", () => {
      this.notifyMapViewChanged();
    });
  }

  private fitBounds(
    bounds: MapBounds,
    padding: MapPadding,
    options: maplibregl.FitBoundsOptions = {},
  ): void {
    this.mapController.fitBounds(
      [
        [bounds.west, bounds.south],
        [bounds.east, bounds.north],
      ],
      {
        padding,
        maxZoom: MAX_MAP_ZOOM,
        duration: 900,
        essential: true,
        ...options,
      },
    );
  }

  private setupAchievementRegions(documentId: number): void {
    let setRegion:
      ReturnType<typeof createAchievementRegionOverlay> | undefined;
    let latestGeneration = 0;
    let selection: AchievementRegionCommand | undefined;
    let drawnFeature: string | null = null;
    const canvas = this.map.getCanvas();
    let fittedWidth = 0;
    let fittedHeight = 0;

    const reveal = () => {
      if (
        !selection?.featureGeoJson ||
        drawnFeature === selection.featureGeoJson
      )
        return;
      setRegion ??= createAchievementRegionOverlay(this.map);
      this.regionFade = setRegion(
        JSON.parse(selection.featureGeoJson),
        maskFadeInMs,
      );
      drawnFeature = selection.featureGeoJson;
    };
    const fit = (bounds: MapBounds | null) => {
      if (!selection) return;
      const { padding } = selection;
      // Flutter can report its new padding before the native WebView resizes.
      fittedWidth = canvas.clientWidth;
      fittedHeight = canvas.clientHeight;
      if (
        fittedWidth <= padding.left + padding.right ||
        fittedHeight <= padding.top + padding.bottom
      )
        return;
      if (!bounds) {
        // A reloaded document already has the user's center and zoom.
        this.mapController.setTemporaryBoundsPadding(padding);
        reveal();
        return;
      }
      // Center the globe in the visible viewport. A large relative offset can
      // push the target past the horizon. Ease directly between country scales
      // instead of zooming out to show the whole flight path.
      this.fitBounds(bounds, padding, { absolutePadding: true, linear: true });
      if (this.map.isMoving()) this.map.once("moveend", reveal);
      else reveal();
    };
    const refitAfterResize = () => {
      if (!selection?.featureGeoJson) return;
      // Wait for resize's own moveend. A newer command may already have
      // fitted this size, even if the previous padding also fit on screen.
      queueMicrotask(() => {
        if (
          !selection?.featureGeoJson ||
          (canvas.clientWidth === fittedWidth &&
            canvas.clientHeight === fittedHeight)
        )
          return;
        this.map.off("moveend", reveal);
        this.mapController.cancelCamera({ keepPadding: true });
        fit(selection.bounds);
      });
    };
    this.map.on("resize", refitAfterResize);
    this.map.once("remove", () => {
      selection = undefined;
      this.map.off("resize", refitAfterResize);
      this.map.off("moveend", reveal);
    });
    window.applyAchievementRegionCommand = (command) => {
      const { document, generation, revision, featureGeoJson } = command;
      if (document !== documentId || generation <= latestGeneration) {
        return false;
      }
      latestGeneration = generation;
      // An acknowledgement can be lost. A retry must leave subsequent
      // manual pans and camera moves from other tabs alone.
      if (!selection && featureGeoJson === null)
        return { document, generation };
      const padding = command.padding;
      if (
        selection?.revision === revision &&
        selection.featureGeoJson === featureGeoJson &&
        selection.padding.top === padding.top &&
        selection.padding.right === padding.right &&
        selection.padding.bottom === padding.bottom &&
        selection.padding.left === padding.left
      ) {
        return { document, generation };
      }

      // stop() emits moveend synchronously. Retire the previous reveal first.
      this.map.off("moveend", reveal);
      this.locationFollowController.cancel();
      // Back to the country list only removes the mask. Resetting absolute
      // padding would visibly move the globe away from the card.
      this.mapController.cancelCamera({ keepPadding: revision !== null });
      // Fade out as the camera leaves. Keep the mask during a card resize
      // and clear it immediately when switching to another map tab.
      if (
        revision === null ||
        (drawnFeature && drawnFeature !== featureGeoJson)
      ) {
        this.regionFade = setRegion?.(
          null,
          revision === null ? 0 : maskFadeOutMs,
        );
        drawnFeature = null;
      }
      const wasShowingList = selection?.featureGeoJson === null;
      selection = revision === null ? undefined : command;
      if (!selection) {
        this.lastRegionBounds = null;
      } else if (featureGeoJson) {
        this.lastRegionBounds = selection.bounds;
        fit(selection.bounds);
      } else if (wasShowingList) {
        // Back keeps the camera still. A later card resize can reuse the
        // previous fit without bringing back its mask.
        if (this.lastRegionBounds) fit(this.lastRegionBounds);
        else this.map.easeTo({ padding });
      }
      return { document, generation };
    };
  }

  /**
   * Setup all window methods that Flutter can call
   */
  setupFlutterCallableMethods(): void {
    const documentId = window.EXTERNAL_PARAMS?.achievement_map_document;
    let stopObservingTaps: (() => void) | undefined;
    window.setMapTapEnabled = (enabled) => {
      if (enabled) {
        stopObservingTaps ??= observeSingleMapTap(this.map, () => {
          window.onMapTap?.postMessage("");
        });
      } else {
        stopObservingTaps?.();
        stopObservingTaps = undefined;
      }
    };
    this.map.once("remove", () => stopObservingTaps?.());
    if (typeof documentId === "number")
      this.setupAchievementRegions(documentId);

    // Update location marker
    window.updateLocationMarker = (
      lng: number,
      lat: number,
      show: boolean = true,
      flyto: boolean = false,
    ) => {
      if (show) {
        this.locationMarker.setLngLat([lng, lat]).addTo(this.map);
        this.locationFollowController.update(lng, lat, flyto);
      } else {
        this.locationFollowController.cancel();
        this.locationMarker.remove();
      }
    };

    // Get current map view
    window.getCurrentMapView = () => {
      const center = this.map.getCenter();
      return JSON.stringify({
        lng: center.lng,
        lat: center.lat,
        zoom: this.map.getZoom(),
      });
    };

    window.getMapAttribution = () => this.getMapAttribution();

    // Refresh map data - allows Flutter to trigger a data refresh
    window.refreshMapData = () => this.mapController.refreshMapData();
    window.captureMapScreenshot = async (waitForCamera = false) => {
      // The camera can still be fitting the region after the card closes.
      if (waitForCamera) {
        if (this.map.isMoving()) await this.map.once("moveend");
        await this.regionFade;
      }
      return this.mapController.captureScreenshot();
    };

    // Focus a journey within the visible area above its Flutter detail card.
    window.flyToBounds = (bounds, padding) => this.fitBounds(bounds, padding);

    // Return from journey details to the camera saved before opening them.
    window.flyToView = (view) => {
      this.mapController.flyTo({
        center: [view.lng, view.lat],
        zoom: view.zoom,
        duration: 900,
        essential: true,
      });
    };
  }

  /**
   * Initialize all Flutter bridge functionality
   * Call this after map is loaded and all dependencies are ready
   */
  initialize(): void {
    this.setupMapEventListeners();
    this.setupFlutterCallableMethods();
  }
}

/**
 * Helper function to notify Flutter that WebView is ready
 * Can be called before FlutterBridge is initialized
 */
export function notifyFlutterReady(): void {
  window.readyForDisplay?.postMessage(
    String(window.EXTERNAL_PARAMS?.achievement_map_document ?? ""),
  );
}
