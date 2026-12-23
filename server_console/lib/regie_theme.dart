import 'package:flutter/material.dart';

// Couleurs fonctionnelles partagées avec les lecteurs CinéVault.
const ink = Color(0xFF101113);
const rail = Color(0xFF15161A);
const panel = Color(0xFF1D1F23);
const raised = Color(0xFF26282D);
const raisedHi = Color(0xFF303239);
const line = Color(0xFF3C3F46);
const lineSoft = Color(0xFF2F3136);

// ── Texte ──
const foreground = Color(0xFFF2F3F5);
const muted = Color(0xFFBFC2CA);
const subtle = Color(0xFFA3A6AE);
const disabledText = Color(0xFF858891);

// ── Or de marque (échantillonné sur cinevault-mark.png) ──
const gold = Color(0xFFFFC583);
const goldHi = Color(0xFFFFD69E);
const goldDeep = Color(0xFFD89455);
const goldInk = Color(0xFF2A1707);
const goldSurface = Color(0xFF383028);

// ── Accent d'interface ──
const accent = gold;
const accentHover = goldHi;
const accentInk = goldInk;
const accentSoft = goldSurface;

// ── Signaux ──
const green = Color(0xFF8ADDB2);
const greenSoft = Color(0xFF263931);
const warning = Color(0xFFFFAB75);
const warningSoft = Color(0xFF423128);
const red = Color(0xFFFF9DAA);
const redSoft = Color(0xFF42292D);
const blue = Color(0xFF9AB7D2);

// ── Rayons (échelle du design system) ──
const radiusXs = 4.0;
const radiusSm = 8.0;
const radiusMd = 12.0;
const radiusLg = 16.0;
const radiusXl = 24.0;

const motionFast = Duration(milliseconds: 140);
const motionStandard = Duration(milliseconds: 220);
const motionCurve = Curves.easeOutCubic;

// ── Typographie ──
const fontFamily = 'Segoe UI';
const monoFamily = 'Cascadia Mono';
const monoFallback = ['Consolas', 'Courier New'];

const logoAsset = 'assets/cinevault-mark.png';

/// Dégradé du logo, pour les rares accents de marque.
const goldGradient = LinearGradient(
  begin: Alignment.topLeft,
  end: Alignment.bottomRight,
  colors: [goldHi, gold, goldDeep],
);
