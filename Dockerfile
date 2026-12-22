# The release image: the static musl binary from `Scripts/build-release.sh` in an empty base (no
# toolchain, no libc). Copy the binary to the build context root as `rivulet` before building. The
# working directory initializes ownership of a fresh Docker volume.
FROM scratch
COPY --chmod=0755 rivulet /rivulet
USER 10001:10001
WORKDIR /var/lib/rivulet
ENTRYPOINT ["/rivulet"]
