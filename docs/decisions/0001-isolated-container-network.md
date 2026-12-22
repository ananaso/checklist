# 0001 Isolated container network

**Status.** Accepted.

**Decision.** The checklist container runs on its own Podman network with `isolate=strict`. The port published on
the server's loopback address, which Caddy uses, is the only way in.

**Why.** On Podman's default network, every container can connect to every other one on any port, whatever
`PublishPort` says. The server trusts the `Remote-User` header, so another container could
skip Caddy and Authelia and read or change anyone's checklists.

**Rejected.**

- **A separate network without `isolate`, or with `isolate=true`.** Neither keeps out containers on the default
  network: `isolate=true` only separates networks that both set it. In a test with rootful Podman 4.9.3 and netavark
  1.17, a container on the default network reached both, and was blocked only by `isolate=strict`.
- **`Network=pasta`.** It would give each container a private network without a network file, but Podman refuses it for
  containers run by root ("pasta networking is only supported for rootless mode"), so the service would not start.
- **Running the containers as another user (rootless), where pasta is the default.** Podman itself would no longer run
  as root, but the apps already run as unprivileged users through `UIDMap`. Moving would mean a
  separate setup for that user (ID range, image storage, update timer) and new owners for the data. Worth another look
  if the server starts running images from less trusted sources.
- **`Network=none` with a Unix socket.** The strongest isolation, but the app and its health check would have to
  change to use a socket.
- **`Network=host`.** The container could reach every service on the server's loopback address.

**Consequences.** There is a `checklist.network` file to install next to `checklist.container`. Other containers cannot
call this one, nor it them, which nothing here needs. Processes on the server itself can still reach the published port.
