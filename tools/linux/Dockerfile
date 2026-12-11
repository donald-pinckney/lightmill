# Lightmill's Linux test environment: Swift plus the C libraries LightmillCore links
# (SQLite, zlib, bzip2) and Vulkan with Mesa's software driver for the GPU tests.
# Build once, then run the tests in it (tools/linux/test.sh).
FROM swift:6.1-noble
RUN apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends \
      libsqlite3-dev zlib1g-dev libbz2-dev libvulkan-dev mesa-vulkan-drivers \
 && rm -rf /var/lib/apt/lists/*
