# Devcontainer workspace

The workspace is relabeled for container access (SELinux `container_file_t`) by
`devcontainer-up` on the host. If that label gets reset on the host, workspace files
suddenly fail with "Permission denied" (reading, writing, running binaries, creating
symlinks) even though ownership and modes look fine. When you see that, don't work
around it (copying the project elsewhere, changing permissions): ask the user to
restart the container by rerunning `devcontainer-up` on the host.
