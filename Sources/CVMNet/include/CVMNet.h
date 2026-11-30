#ifndef SCHLEUSE_CVMNET_H
#define SCHLEUSE_CVMNET_H
#include <stddef.h>
#include <stdint.h>
#include <os/availability.h>
typedef struct SCVMNet SCVMNet;
typedef void (*SCVMNetReceive)(void *, const uint8_t *, size_t);
typedef void (*SCVMNetDispose)(void *);
// Blocking setup, at most 10 seconds. Call off the application main thread.
SCVMNet *SCVMNetCreate(const char *interface_name, unsigned interface_index,
                      const char *gateway, const uint8_t mac[6], int *error)
API_AVAILABLE(macos(26.0));
int SCVMNetSetReceiver(SCVMNet *, void *, SCVMNetReceive, SCVMNetDispose)
API_AVAILABLE(macos(26.0));
int SCVMNetSend(SCVMNet *, const uint8_t *, size_t) API_AVAILABLE(macos(26.0));
// Consumes the handle; asynchronous stop keeps callbacks/context alive until
// vmnet confirms shutdown. Never call send/set-receiver after this function.
void SCVMNetClose(SCVMNet *) API_AVAILABLE(macos(26.0));
// Consumes ownership and waits for native teardown. Background threads only.
int SCVMNetCloseAndWait(SCVMNet *) API_AVAILABLE(macos(26.0));
#endif
