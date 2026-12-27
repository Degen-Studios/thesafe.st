// apps/web/src/lib/protocol/launchPause.ts

/**
 * Frontend-only pause switch for new token launches during the v1.1 curve
 * upgrade window. This never pauses or blocks trading: existing tokens keep
 * buying and selling normally, and Buy and Sell buttons stay untouched.
 * Flip LAUNCHES_PAUSED to false when launches resume.
 */
export const LAUNCHES_PAUSED = true;

/** Site-wide banner copy shown above every page while new launches are paused. */
export const LAUNCH_PAUSE_BANNER =
	'New launches paused while v1.1 curve upgrades are finalized. Existing tokens trade normally.';

/** Tooltip for every disabled launch control while new launches are paused. */
export const LAUNCH_PAUSE_BUTTON_TITLE =
	'New launches are paused while v1.1 curve upgrades are finalized.';