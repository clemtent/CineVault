'use strict';

function describeBounds(bounds, display) {
  const area = display.workArea;
  return { displayId: String(display.id), x: bounds.x - area.x, y: bounds.y - area.y,
    width: bounds.width, height: bounds.height };
}

function restoreBounds(saved, displays, fallback) {
  if (!saved || !['x', 'y', 'width', 'height'].every(key => Number.isFinite(saved[key]))) return {};
  const missing = !displays.some(display => String(display.id) === saved.displayId);
  const area = (displays.find(display => String(display.id) === saved.displayId) || fallback).workArea;
  const width = Math.round(Math.min(area.width, Math.max(280, saved.width)));
  const height = Math.round(Math.min(area.height, Math.max(160, saved.height)));
  const dx = missing ? area.width - width - 16 : saved.x;
  const dy = missing ? 16 : saved.y;
  return { x: Math.round(area.x + Math.min(area.width - width, Math.max(0, dx))),
    y: Math.round(area.y + Math.min(area.height - height, Math.max(0, dy))), width, height };
}

module.exports = { describeBounds, restoreBounds };
