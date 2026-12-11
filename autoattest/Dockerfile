# NodeUp autoattest. Build from the repository root:
#   docker build -f autoattest/Dockerfile -t nodeup-autoattest:<tag> .
# goal and algokey come from the official go-algorand tarball, checked against the pin in .github/workflows/check.yml.
FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0 AS algorand
ARG ALGORAND_VERSION=5.1.1
ARG ALGORAND_SHA256=d4b1519ab3e7270591e5c0feccc573c23545b85e31208aa52874c5f3740ea2f5
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL --proto '=https' -o /node.tar.gz \
      "https://github.com/algorand/go-algorand/releases/download/v${ALGORAND_VERSION}-stable/node_stable_linux-amd64_${ALGORAND_VERSION}.tar.gz" \
 && echo "${ALGORAND_SHA256}  /node.tar.gz" | sha256sum -c - \
 && mkdir /out && tar -xzf /node.tar.gz -C /out bin/goal bin/algokey && rm /node.tar.gz

FROM debian:trixie-slim@sha256:8aa5a7bf5a1955bddbe7d74fcdd0b91ab30e74362a8b73af672b0481b35b44a0
RUN apt-get update \
 && apt-get install -y --no-install-recommends bash jq openssl curl ca-certificates git gnupg gpgv dpkg rpm tar python3 \
 && rm -rf /var/lib/apt/lists/*
COPY --from=algorand /out/bin/goal /out/bin/algokey /usr/local/bin/
COPY release.sh release-version.sh release-sources.json /opt/nodeup/
COPY lib/terminal.sh lib/sources.sh /opt/nodeup/lib/
COPY autoattest/tiers.py autoattest/autoattest.sh autoattest/publish-s3.sh /opt/nodeup/autoattest/
# Writes go only to the mounted state and files volumes; autoattest.sh puts TMPDIR and HOME under AUTOATTEST_STATE.
RUN useradd --system --uid 10001 --user-group --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin autoattest \
 && mkdir -p /state /files \
 && chown 10001:10001 /state /files
ENV AUTOATTEST_STATE=/state AUTOATTEST_FILES=/files
USER 10001:10001
ENTRYPOINT ["/opt/nodeup/autoattest/autoattest.sh"]
CMD ["loop"]
