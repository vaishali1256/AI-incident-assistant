# Where the base image comes from. The checksum below is the same in every registry.
ARG BASES=public.ecr.aws/docker/library
# The sign-in library comes from npm, pinned by its checksum.
FROM ${BASES}/python:3.14-slim@sha256:f184ac0582d6fbb935f7398493e0e2dc0a378afb0ee0ce9fe9cf42529e419f76 AS msal
ADD --checksum=sha256:66b396d6c04a6af4173c3b0e950a5821906c993af8f8f17cadae821f1868bdf1 \
  https://registry.npmjs.org/@azure/msal-browser/-/msal-browser-5.32.0.tgz /msal.tgz
RUN mkdir /msal && tar -xzf /msal.tgz -C /msal

FROM ${BASES}/python:3.14-slim@sha256:f184ac0582d6fbb935f7398493e0e2dc0a378afb0ee0ce9fe9cf42529e419f76
WORKDIR /app
COPY requirements.txt ./
RUN pip install --no-cache-dir --require-hashes -r requirements.txt
COPY web.py ./
COPY static ./static
COPY --from=msal --chmod=644 /msal/package/lib/msal-browser.min.js ./static/
USER 10001
CMD ["uvicorn", "web:app", "--host", "0.0.0.0", "--port", "8080", "--no-access-log"]
