#import "../Vendor/m1ddc/port_switch_ddc.h"
#import <IOKit/IOMessage.h>

enum {
    PortSwitchCanSystemSleep = kIOMessageCanSystemSleep,
    PortSwitchSystemWillSleep = kIOMessageSystemWillSleep,
    PortSwitchSystemHasPoweredOn = kIOMessageSystemHasPoweredOn,
};
