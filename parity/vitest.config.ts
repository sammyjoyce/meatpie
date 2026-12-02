import { defineConfig } from "vitest/config";

// The oracle's packages export their TypeScript source under the "source" condition, so the checks run the pinned
// source and not a published build.
export default defineConfig({
	test: {
		environment: "node",
		include: ["src/**/*.test.ts"],
		globalSetup: ["src/verify-oracle.ts"],
		testTimeout: 60_000,
	},
	resolve: { conditions: ["source"] },
	ssr: { resolve: { conditions: ["source"] } },
	server: { watch: { ignored: ["**/.oracle/**"] } },
});
