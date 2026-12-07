# The chat chaincode as a service: one small image, run once per set of rules next to a company's peer.
#
# It holds every set of rules a release can run: the newest, and the one before it for a workspace
# whose companies have not all moved yet.
#   /usr/local/bin/chat-1   rules 1, as release 0.3.0 ran them (the rules1 folder, never changed)
#   /usr/local/bin/chat-2   rules 2
#   /usr/local/bin/chat     the newest rules, for the sandbox, which only ever runs those
FROM golang:1.26-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY *.go ./
COPY rules1 rules1
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/chat-2 . \
 && CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /out/chat-1 ./rules1

FROM alpine:3.23
RUN adduser -D -u 10001 chaincode
COPY --from=build /out/chat-1 /out/chat-2 /usr/local/bin/
COPY --from=build /out/chat-2 /usr/local/bin/chat
USER chaincode
EXPOSE 9999
ENTRYPOINT ["/usr/local/bin/chat"]
