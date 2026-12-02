// The oracle's own storage test suite, as the parity driver uses it. See `oracle.ts`.

export {
	commitWrites,
	createExpectAssertions,
	createStorageConformance,
	registerStorageConformance,
	type StorageConformanceAssertions,
	type StorageConformanceOptions,
	type StorageConformanceProvider,
	type StorageConformanceRunner,
} from "@earendil-works/pi-durable/testing";
