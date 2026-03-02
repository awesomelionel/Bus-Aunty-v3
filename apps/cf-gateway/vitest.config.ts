import { defineWorkersConfig } from "@cloudflare/vitest-pool-workers/config"

export default defineWorkersConfig({
  test: {
    include: ["src/**/*.test.ts"],
    poolOptions: {
      workers: {
        wrangler: { configPath: "./wrangler.toml" },
        miniflare: {
          kvNamespaces:   ["DEVICE_CACHE"],
          d1Databases:    ["DEVICES_DB"],
          queueProducers: { DEVICE_EVENTS: { queueName: "eink-device-events" } },
          bindings:       { WORKER_SECRET: "test-secret" },
        },
      },
    },
  },
})
