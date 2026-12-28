#import "menu_internal.h"
#import "quota.h"

static NSString *const profilesKey=@"SDAgentProfiles";
static NSString *clean(NSString *s) {
    return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

NSArray<NSDictionary *> *sd_profiles(NSUserDefaults *store, BOOL discover) {
    static dispatch_once_t observerOnce;
    dispatch_once(&observerOnce, ^{
        sd_set_usage_observer(^{ sd_refresh_panels(); });
    });
    NSMutableArray *result=[NSMutableArray new];
    for (NSDictionary *saved in [store arrayForKey:profilesKey]) {
        NSMutableDictionary *profile=saved.mutableCopy;
        profile[@"path"]=sd_profile_folder(saved[@"provider"],saved[@"path"]);
        [result addObject:profile];
    }
    if (!discover) return result;
    // Inspect directory names only. No account data, keys or session contents.
    static NSArray *local;
    static NSDate *scanned;
    if (!local || -scanned.timeIntervalSinceNow > 30) {
        NSMutableArray *items=[NSMutableArray new];
        NSDictionary *names=@{@".claude":@"Claude",@".codex":@"ChatGPT · Codex"};
        NSFileManager *fm=NSFileManager.defaultManager;
        for (NSString *dir in [[fm contentsOfDirectoryAtPath:NSHomeDirectory() error:NULL] sortedArrayUsingSelector:@selector(compare:)]) {
            for (NSString *prefix in names) {
                BOOL primary=[dir isEqual:prefix];
                if (!primary && ![dir hasPrefix:[prefix stringByAppendingString:@"-"]]) continue;
                NSString *path=[NSHomeDirectory() stringByAppendingPathComponent:dir];
                NSString *marker=[prefix isEqual:@".codex"] ? @"config.toml" : @"settings.json";
                if (![fm fileExistsAtPath:[path stringByAppendingPathComponent:marker]]) continue;
                [items addObject:@{@"id":dir,@"provider":names[prefix],@"name":primary?@"Default":[dir substringFromIndex:prefix.length+1],@"path":path}];
            }
        }
        NSString *agyDir=[NSHomeDirectory() stringByAppendingPathComponent:@".gemini/antigravity-cli"];
        if ([fm fileExistsAtPath:[agyDir stringByAppendingPathComponent:@"settings.json"]]) {
            [items addObject:@{@"id":@".antigravity-cli",@"provider":@"Antigravity",@"name":@"Default",@"path":agyDir}];
        }
        local=items.copy;
        scanned=NSDate.date;
    }
    for (NSDictionary *entry in local) {
        if (![[result valueForKey:@"path"] containsObject:entry[@"path"]] &&
            ![[store stringArrayForKey:@"SDHiddenProfiles"] containsObject:entry[@"id"]]) [result addObject:entry];
    }
    return result;
}

BOOL sd_profile_add(NSUserDefaults *store, NSString *provider, NSString *name, NSString *path) {
    provider=clean(provider); name=clean(name); path=sd_profile_folder(provider,clean(path));
    if (!provider.length || !name.length || (path.length && !path.isAbsolutePath)) return NO;
    NSMutableArray *items=[sd_profiles(store,NO) mutableCopy];
    for (NSDictionary *entry in items) {
        if ([entry[@"provider"] caseInsensitiveCompare:provider]==NSOrderedSame &&
            ((path.length && [entry[@"path"] isEqual:path]) || [entry[@"name"] caseInsensitiveCompare:name]==NSOrderedSame)) return NO;
    }
    [items addObject:@{@"id":NSUUID.UUID.UUIDString,@"provider":provider,@"name":name,@"path":path ?: @""}];
    [store setObject:items forKey:profilesKey];
    return YES;
}
void sd_profile_remove(NSUserDefaults *store, NSString *key) {
    sd_forget_usage(key);
    if ([key hasPrefix:@"."]) {
        NSMutableSet *hidden=[NSMutableSet setWithArray:[store stringArrayForKey:@"SDHiddenProfiles"] ?: @[]];
        [hidden addObject:key];
        [store setObject:hidden.allObjects forKey:@"SDHiddenProfiles"];
    } else {
        NSArray *items=[sd_profiles(store,NO) filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"id != %@",key]];
        [store setObject:items forKey:profilesKey];
    }
}
void sd_manage_profile(NSString *command) {
    NSArray *parts=[command componentsSeparatedByString:@"\t"];
    if (parts.count!=3) return;
    NSUserDefaults *store=NSUserDefaults.standardUserDefaults;
    if ([parts[0] isEqual:@"addProfile"]) {
        sd_ui_close_menu_panel();
        NSAlert *alert=[NSAlert new];
        alert.messageText=@"Add AI profile";
        alert.informativeText=@"Only a name and optional local path are stored.";
        NSStackView *fields=[NSStackView new];
        fields.orientation=NSUserInterfaceLayoutOrientationVertical;
        fields.spacing=8;
        fields.frame=NSMakeRect(0,0,300,96);
        NSPopUpButton *providerPicker=[[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
        [providerPicker addItemsWithTitles:@[@"Claude",@"ChatGPT · Codex",@"Antigravity",@"Grok"]];
        providerPicker.accessibilityLabel=@"Provider";
        [fields addArrangedSubview:providerPicker];
        [providerPicker.widthAnchor constraintEqualToConstant:300].active=YES;
        NSTextField *nameField=[NSTextField textFieldWithString:@""];
        nameField.placeholderString=@"Profile name (e.g. Work, Personal)";
        nameField.accessibilityLabel=@"Profile name";
        [fields addArrangedSubview:nameField];
        [nameField.widthAnchor constraintEqualToConstant:300].active=YES;
        NSTextField *pathField=[NSTextField textFieldWithString:@""];
        pathField.placeholderString=@"Profile folder (optional)";
        pathField.accessibilityLabel=@"Profile folder";
        [fields addArrangedSubview:pathField];
        [pathField.widthAnchor constraintEqualToConstant:300].active=YES;
        alert.accessoryView=fields;
        [alert.window setInitialFirstResponder:nameField];
        [alert addButtonWithTitle:@"Add"];
        [alert addButtonWithTitle:@"Cancel"];
        while ([alert runModal]==NSAlertFirstButtonReturn) {
            NSString *prov=providerPicker.titleOfSelectedItem ?: @"";
            if (sd_profile_add(store,prov,nameField.stringValue,pathField.stringValue)) break;
            alert.informativeText=@"Enter a unique profile name. Use a full path or leave it blank.";
        }
    } else if ([parts[0] isEqual:@"removeProfile"]) {
        sd_profile_remove(store,parts[1]);
    } else if ([parts[0] isEqual:@"refreshUsage"]) {
        sd_refresh_usage(parts[1]);
    } else {
        for (NSDictionary *p in sd_profiles(store,YES)) if ([p[@"id"] isEqual:parts[1]]) {
            NSURL *url=[NSURL fileURLWithPath:p[@"path"]];
            if (url.hasDirectoryPath) [NSWorkspace.sharedWorkspace openURL:url];
        }
    }
    sd_refresh_panels();
}
