# Where the base image comes from. The checksum below is the same in every registry.
ARG BASES=public.ecr.aws/docker/library
FROM ${BASES}/python:3.14-slim@sha256:f184ac0582d6fbb935f7398493e0e2dc0a378afb0ee0ce9fe9cf42529e419f76
WORKDIR /app
COPY requirements.txt ./
RUN pip install --no-cache-dir --require-hashes -r requirements.txt
COPY *.py ./
USER 10001
CMD ["python", "runner.py"]
