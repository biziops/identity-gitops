FROM golang:1.26.9-alpine3.23@sha256:96123126ac58e910f4dd3619a8901e2fb6d1ad84b59b1232cac7c9ea65a8f888 AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY pkg ./pkg
COPY functions/payment-registry-api ./functions/payment-registry-api
RUN CGO_ENABLED=0 go build -trimpath -ldflags='-s -w' -o /payment-registry-api ./functions/payment-registry-api

FROM alpine:3.23@sha256:85fe1e81d6758c208f3e1eed4338a1997e19d4be002d4dd32d3100c9a8c010a0
RUN apk add --no-cache ca-certificates && addgroup -S payment && adduser -S -G payment payment
COPY --from=build /payment-registry-api /usr/local/bin/payment-registry-api
USER payment
EXPOSE 8080
ENTRYPOINT ["/usr/local/bin/payment-registry-api"]
