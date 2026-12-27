<!-- apps/web/src/routes/+error.svelte -->
<script lang="ts">
	import { page } from '$app/state';

	import { LAUNCH_PAUSE_BUTTON_TITLE, LAUNCHES_PAUSED } from '#lib/protocol/launchPause.ts';

	let status = $derived(page.status || 500);
	let heading = $derived(status === 404 ? 'Page Not Found' : 'Unexpected Protocol View Error');
	let message = $derived(
		page.error?.message ||
			(status === 404
				? 'The requested route or token suite address could not be found on TheSafe.st.'
				: 'An unexpected error occurred while rendering this view.')
	);
</script>

<svelte:head>
	<title>{status} | TheSafe.st</title>
</svelte:head>

<section
	class="mx-auto my-12 max-w-xl rounded-2xl border border-base-300 bg-base-200 p-8 text-center"
>
	<div
		class="mx-auto inline-flex h-14 w-14 items-center justify-center rounded-xl border border-primary/40 bg-primary/10 font-mono text-xl font-bold text-primary"
	>
		{status}
	</div>

	<h1 class="mt-4 text-2xl font-bold tracking-tight text-base-content">{heading}</h1>
	<p class="mt-2 text-sm leading-relaxed text-base-content/70">{message}</p>

	<div class="mt-6 flex flex-wrap items-center justify-center gap-3">
		<a href="/" class="btn btn-primary btn-sm font-semibold">Return to Explorer</a>
		{#if LAUNCHES_PAUSED}
			<button
				type="button"
				class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs"
				disabled
				title={LAUNCH_PAUSE_BUTTON_TITLE}
				data-testid="error-launch-btn"
			>
				Launch a Token Suite
			</button>
		{:else}
			<a href="/launch" class="btn btn-ghost btn-sm border border-base-300 font-mono text-xs">
				Launch a Token Suite
			</a>
		{/if}
	</div>
</section>
