FROM python:3.13-alpine@sha256:540c7d91f98ff6880174c40e99067bf5941eb54d818a7a5e094d188b196a934d
RUN python -m pip install --no-cache-dir --only-binary=:all: cryptography==50.0.2 cffi==2.0.0 pycparser==2.23
WORKDIR /app
COPY tools/credential-rotator/rotate.py /app/rotate.py
RUN python -m py_compile /app/rotate.py && python -c 'import cryptography; assert cryptography.__version__ == "50.0.2"'
USER 65532:65532
CMD ["python3", "/app/rotate.py"]
