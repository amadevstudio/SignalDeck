#import <Foundation/Foundation.h>

BOOL sd_is_system_port_process(NSString *execPath, NSString *proc) {
    static NSSet<NSString *> *daemons;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        daemons = [NSSet setWithArray:@[@"rapportd", @"mDNSResponder", @"sharingd", @"AirPlayXPCHelper",
            @"ControlCenter", @"identityservicesd", @"symptomsd", @"netbiosd", @"configd", @"launchd",
            @"apsd", @"remotepairingd", @"usbmuxd", @"kdc", @"smbd"]];
    });
    if ([daemons containsObject:proc]) return YES;
    if ([execPath hasPrefix:@"/System/"] || [execPath hasPrefix:@"/usr/libexec/"]) return YES;
    return NO;
}

NSMutableSet<NSString *> *sd_hidden_ports_set(void) {
    NSArray *arr = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"SDHiddenPorts"];
    return [NSMutableSet setWithArray:arr ?: @[]];
}

void sd_save_hidden_ports_set(NSSet<NSString *> *set) {
    [NSUserDefaults.standardUserDefaults setObject:set.allObjects forKey:@"SDHiddenPorts"];
}

// A bundle owns its embedded helpers. CLI processes stay separate by project.
NSArray *sd_group_ports(NSArray *rawRows, NSString *stateTag) {
    NSMutableArray *order=[NSMutableArray array];
    NSMutableDictionary *groups=[NSMutableDictionary dictionary];
    for (NSArray *r in rawRows) {
        NSString *port=r[1], *pid=r[2], *proc=r[3], *proj=r[4];
        NSString *bundle=r.count>5 ? r[5] : @"";
        NSArray *key=bundle.length ? @[bundle] : @[proc,proj];
        NSMutableDictionary *group=groups[key];
        if (!group) {
            group=[@{@"title":bundle.length ? bundle.lastPathComponent.stringByDeletingPathExtension : proc,
                     @"project":bundle.length ? @"" : proj, @"bundle":bundle,
                     @"pids":[NSMutableOrderedSet orderedSet],@"ports":[NSMutableOrderedSet orderedSet],
                     @"keys":[NSMutableOrderedSet orderedSet],@"listeners":[NSMutableDictionary dictionary]} mutableCopy];
            groups[key]=group;
            [order addObject:key];
        }
        [group[@"pids"] addObject:pid];
        [group[@"ports"] addObject:port];
        [group[@"keys"] addObject:[NSString stringWithFormat:@"%@:%@",proc,port]];
        NSMutableDictionary *listeners=group[@"listeners"];
        if (!listeners[pid]) listeners[pid]=[NSMutableArray array];
        [listeners[pid] addObject:port];
    }
    NSMutableArray *out=[NSMutableArray array];
    for (NSArray *key in order) {
        NSDictionary *g=groups[key];
        NSMutableArray *listeners=[NSMutableArray array];
        for (NSString *pid in g[@"pids"]) [listeners addObject:[g[@"listeners"][pid] componentsJoinedByString:@", "]];
        [out addObject:@[@"portGroup",g[@"title"],g[@"project"],
                         [[g[@"pids"] array] componentsJoinedByString:@","],
                         [[g[@"ports"] array] componentsJoinedByString:@","],stateTag,
                         [[g[@"keys"] array] componentsJoinedByString:@","],g[@"bundle"],
                         [listeners componentsJoinedByString:@"|"]]];
    }
    return out;
}
