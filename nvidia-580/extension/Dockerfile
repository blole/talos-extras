ARG KMOD=scratch
FROM ${KMOD} AS kmod

FROM scratch
COPY manifest.yaml /manifest.yaml
COPY nvidia.conf /rootfs/usr/local/lib/modprobe.d/nvidia.conf
COPY --from=kmod /usr/lib/modules /rootfs/usr/lib/modules
COPY --from=kmod /usr/share/doc/nvidia-580 /rootfs/usr/local/share/doc/nvidia-580
