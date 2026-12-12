FROM rust:1.94.1-bookworm@sha256:6ae102bdbf528294bc79ad6e1fae682f6f7c2a6e6621506ba959f9685b308a55 AS crypto
WORKDIR /src/crypto_core
COPY src/crypto_core/ ./
ARG CARGO_BUILD_JOBS=1
RUN cargo build --locked --release --jobs ${CARGO_BUILD_JOBS} --bin securemesh-crypto
COPY src/key_directory/ /src/key_directory/
RUN CARGO_TARGET_DIR=/src/key_directory/target cargo build --locked --release --jobs ${CARGO_BUILD_JOBS} --manifest-path /src/key_directory/Cargo.toml --bin founding_public

FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble@sha256:aac50ceef10391e78a899e3d2ccd00bbafa2dcb56ccf4586cbccf00edb84fc21 AS build
# Official .NET 10 release metadata supplies this SDK digest. Target: linux/amd64.
ADD https://dotnetcli.blob.core.windows.net/dotnet/Sdk/10.0.111/dotnet-sdk-10.0.111-linux-x64.tar.gz /tmp/sdk.tgz
RUN echo 'aae221be96a3b510d5b6fffefc69d8ad2fa595a1430299419316bb71c65f260a457ca9af24d044e1709b28a9118798caafec535ccfe58f7767c5acb735c00392  /tmp/sdk.tgz' | sha512sum -c - && mkdir /sdk && tar xzf /tmp/sdk.tgz -C /sdk && rm /tmp/sdk.tgz
WORKDIR /src
COPY global.json ./
COPY contracts/runtime/wire.proto contracts/runtime/
COPY src/SecureMesh.Api/ src/SecureMesh.Api/
RUN /sdk/dotnet restore --locked-mode src/SecureMesh.Api && /sdk/dotnet publish --no-restore -c Release -o /output src/SecureMesh.Api

FROM mcr.microsoft.com/dotnet/aspnet:10.0-noble@sha256:aac50ceef10391e78a899e3d2ccd00bbafa2dcb56ccf4586cbccf00edb84fc21 AS runtime
WORKDIR /app
COPY --chmod=0555 deploy/api-healthcheck.sh ./healthcheck
ENV ASPNETCORE_ENVIRONMENT=Production ASPNETCORE_URLS=http://+:8080 KeyPackageValidator=/app/securemesh-crypto FoundingValidator=/app/founding_public StateDirectory=/state
USER 1654:1654
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=6s --start-period=45s CMD ["/app/healthcheck"]
ENTRYPOINT ["dotnet", "/app/SecureMesh.Api.dll"]


# The local-toolchain target accepts only the locked release outputs.
FROM runtime AS prebuilt
COPY --from=provided / /app/
RUN test -x /app/founding_public

FROM runtime AS application
COPY --from=build /output/ ./
COPY --from=crypto /src/crypto_core/target/release/securemesh-crypto ./securemesh-crypto
COPY --from=crypto /src/key_directory/target/release/founding_public ./founding_public
