#include "CVMNet.h"
#include <CoreFoundation/CoreFoundation.h>
#include <vmnet/vmnet.h>
#include <xpc/xpc.h>
#include <dispatch/dispatch.h>
#include <net/if.h>
#include <arpa/inet.h>
#include <sys/uio.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

struct SCVMNet {
    atomic_uint references;
    atomic_bool close_requested;
    vmnet_network_ref network;
    interface_ref interface;
    dispatch_queue_t queue;
    dispatch_semaphore_t started;
    dispatch_semaphore_t closed;
    int stop_status;
    bool start_finished, stop_started;
    vmnet_return_t start_status;
    void *context;
    SCVMNetReceive receive;
    SCVMNetDispose dispose;
};
static void retain_net(SCVMNet *s) { atomic_fetch_add(&s->references, 1); }
static void release_net(SCVMNet *s) {
    if (atomic_fetch_sub(&s->references, 1) != 1) return;
    if (s->dispose && s->context) s->dispose(s->context);
    if (s->network) CFRelease((CFTypeRef)s->network);
    if (s->started) dispatch_release(s->started);
    if (s->closed) dispatch_release(s->closed);
    if (s->queue) dispatch_release(s->queue);
    free(s);
}
static void stop_on_queue(SCVMNet *s) API_AVAILABLE(macos(26.0));
static void did_stop(SCVMNet *s, int result) {
    // Do not destroy a vmnet network while still inside its stop callback.
    // Finish on the next queue turn, then allow reuse of the subnet.
    retain_net(s);
    dispatch_async(s->queue,^{
        if (s->network) { CFRelease((CFTypeRef)s->network); s->network=NULL; }
        s->stop_status=result;
        dispatch_semaphore_signal(s->closed);
        release_net(s);
    });
}
static void stop_on_queue(SCVMNet *s) {
    if (!s->start_finished || s->stop_started) return;
    s->stop_started = true;
    if (!s->interface) { did_stop(s,VMNET_SUCCESS); return; }
    vmnet_interface_set_event_callback(s->interface, VMNET_INTERFACE_PACKETS_AVAILABLE, s->queue, NULL);
    retain_net(s); // native stop callback
    vmnet_return_t status = vmnet_stop_interface(s->interface, s->queue, ^(vmnet_return_t result) {
        did_stop(s,result);
        // stop completion is delivered on the same queue after packet handlers.
        release_net(s);
    });
    if (status != VMNET_SUCCESS) { did_stop(s,status); release_net(s); }
}
static bool tunnel_name(const char *name) {
    if (!name || strlen(name) >= IFNAMSIZ) return false;
    const char *tail = NULL;
    if (!strncmp(name,"utun",4)) tail=name+4;
    else if (!strncmp(name,"tun",3) || !strncmp(name,"ppp",3)) tail=name+3;
    else if (!strncmp(name,"ipsec",5)) tail=name+5;
    if (!tail || !*tail) return false;
    for (;*tail;tail++) if (!isdigit((unsigned char)*tail)) return false;
    return true;
}
SCVMNet *SCVMNetCreate(const char *name, unsigned index, const char *gateway, const uint8_t mac[6], int *error) {
    if (error) *error=VMNET_FAILURE;
    if (!tunnel_name(name) || !index || if_nametoindex(name)!=index || !gateway || !mac) {
        if(error)*error=VMNET_INVALID_ARGUMENT;return NULL;
    }
    vmnet_return_t status=VMNET_FAILURE;
    vmnet_network_configuration_ref config=vmnet_network_configuration_create(VMNET_SHARED_MODE,&status);
    if(!config){if(error)*error=status;return NULL;}
    struct in_addr address, mask;
    inet_pton(AF_INET,"255.255.255.0",&mask);
    // The API's address is the gateway (.1), not the network (.0).
    if(inet_pton(AF_INET,gateway,&address)!=1 || (ntohl(address.s_addr)&255)!=1) {
        CFRelease((CFTypeRef)config);if(error)*error=VMNET_INVALID_ARGUMENT;return NULL;
    }
    status=vmnet_network_configuration_set_external_interface(config,name);
    if(status==VMNET_SUCCESS) status=vmnet_network_configuration_set_ipv4_subnet(config,&address,&mask);
    struct in_addr client={.s_addr=htonl(ntohl(address.s_addr)+1)};
    ether_addr_t ether;memcpy(&ether,mac,6);
    if(status==VMNET_SUCCESS) status=vmnet_network_configuration_add_dhcp_reservation(config,&ether,&client);
    if(status==VMNET_SUCCESS) status=vmnet_network_configuration_set_mtu(config,1500);
    vmnet_network_configuration_disable_nat66(config);
    vmnet_network_configuration_disable_router_advertisement(config);
    vmnet_network_configuration_disable_dns_proxy(config);
    if(status!=VMNET_SUCCESS){CFRelease((CFTypeRef)config);if(error)*error=status;return NULL;}
    vmnet_network_ref network=vmnet_network_create(config,&status);
    CFRelease((CFTypeRef)config);
    if(!network){if(error)*error=status;return NULL;}
    SCVMNet *s=calloc(1,sizeof(*s));
    if(!s){CFRelease((CFTypeRef)network);if(error)*error=VMNET_MEM_FAILURE;return NULL;}
    atomic_init(&s->references,1);atomic_init(&s->close_requested,false);
    s->network=network;s->queue=dispatch_queue_create("schleuse.vmnet",NULL);
    s->started=dispatch_semaphore_create(0);s->start_status=VMNET_SETUP_INCOMPLETE;
    s->closed=dispatch_semaphore_create(0);s->stop_status=VMNET_SETUP_INCOMPLETE;
    xpc_object_t description=xpc_dictionary_create(NULL,NULL,0);
    // The VZ device uses our per-workspace MAC, including after VPN reconnects.
    xpc_dictionary_set_bool(description,vmnet_allocate_mac_address_key,false);
    xpc_dictionary_set_bool(description,vmnet_enable_isolation_key,true);
    xpc_dictionary_set_bool(description,vmnet_enable_tso_key,false);
    xpc_dictionary_set_bool(description,vmnet_enable_checksum_offload_key,false);
    retain_net(s); // asynchronous start callback
    s->interface=vmnet_interface_start_with_network(network,description,s->queue,^(vmnet_return_t result,xpc_object_t details){
        (void)details;s->start_status=result;s->start_finished=true;
        dispatch_semaphore_signal(s->started);
        if(atomic_load(&s->close_requested)) stop_on_queue(s);
        release_net(s);
    });
    xpc_release(description);
    if(!s->interface){s->start_finished=true;s->start_status=VMNET_FAILURE;release_net(s);}
    long waited=s->interface?dispatch_semaphore_wait(s->started,dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC)):1;
    if(waited || s->start_status!=VMNET_SUCCESS || if_nametoindex(name)!=index){
        if(error)*error=waited?VMNET_SETUP_INCOMPLETE:s->start_status!=VMNET_SUCCESS?s->start_status:VMNET_INVALID_ARGUMENT;
        SCVMNetClose(s);return NULL;
    }
    if(error)*error=VMNET_SUCCESS;return s;
}
int SCVMNetSetReceiver(SCVMNet *s, void *context, SCVMNetReceive receive, SCVMNetDispose dispose) {
    if(!s || !context || !receive || !dispose || atomic_load(&s->close_requested)) return VMNET_INVALID_ARGUMENT;
    __block vmnet_return_t result=VMNET_FAILURE;
    dispatch_sync(s->queue,^{
        if(atomic_load(&s->close_requested))return;
        s->context=context;s->receive=receive;s->dispose=dispose;
        result=vmnet_interface_set_event_callback(s->interface,VMNET_INTERFACE_PACKETS_AVAILABLE,s->queue,^(interface_event_t event,xpc_object_t details){
            (void)details;
            if(!(event&VMNET_INTERFACE_PACKETS_AVAILABLE) || atomic_load(&s->close_requested))return;
            uint8_t bytes[65536];
            for(unsigned i=0;i<64 && !atomic_load(&s->close_requested);i++) {
                struct iovec buffer={.iov_base=bytes,.iov_len=sizeof(bytes)};
                struct vmpktdesc packet={.vm_pkt_size=sizeof(bytes),.vm_pkt_iov=&buffer,.vm_pkt_iovcnt=1,.vm_flags=0};
                int count=1;
                if(vmnet_read(s->interface,&packet,&count)!=VMNET_SUCCESS || count!=1)break;
                if(packet.vm_pkt_size>=14 && packet.vm_pkt_size<=1514) s->receive(s->context,bytes,packet.vm_pkt_size);
            }
        });
        if(result!=VMNET_SUCCESS){s->context=NULL;s->receive=NULL;s->dispose=NULL;}
    });
    return result;
}
int SCVMNetSend(SCVMNet *s, const uint8_t *bytes, size_t size) {
    if(!s || !bytes || size<14 || size>1514)return VMNET_INVALID_ARGUMENT;
    __block vmnet_return_t result=VMNET_FAILURE;
    dispatch_sync(s->queue,^{
        if(atomic_load(&s->close_requested))return;
        struct iovec buffer={.iov_base=(void*)bytes,.iov_len=size};
        struct vmpktdesc packet={.vm_pkt_size=size,.vm_pkt_iov=&buffer,.vm_pkt_iovcnt=1,.vm_flags=0};int count=1;
        result=vmnet_write(s->interface,&packet,&count);
        if(result==VMNET_SUCCESS && count!=1)result=VMNET_BUFFER_EXHAUSTED;
    });
    return result;
}
void SCVMNetClose(SCVMNet *s) {
    if(!s)return;
    retain_net(s); // queued close operation; retain before publishing close_requested
    if(atomic_exchange(&s->close_requested,true)){release_net(s);return;}
    dispatch_async(s->queue,^{stop_on_queue(s);release_net(s);});
    release_net(s); // consume caller's ownership
}
int SCVMNetCloseAndWait(SCVMNet *s) {
    if(!s)return VMNET_INVALID_ARGUMENT;
    retain_net(s);
    SCVMNetClose(s);
    long timed_out=dispatch_semaphore_wait(s->closed,dispatch_time(DISPATCH_TIME_NOW,10*NSEC_PER_SEC));
    int result=timed_out?VMNET_SETUP_INCOMPLETE:s->stop_status;
    release_net(s);
    return result;
}
