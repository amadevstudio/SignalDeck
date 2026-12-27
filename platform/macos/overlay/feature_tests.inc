static void featureChecks(void) {
    NSAppleEventDescriptor *event = [NSAppleEventDescriptor appleEventWithEventClass:kCoreEventClass eventID:kAEOpenApplication targetDescriptor:nil returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    assert(!sd_login_event(event));
    [event setParamDescriptor:[NSAppleEventDescriptor descriptorWithEnumCode:keyAELaunchedAsLogInItem] forKeyword:keyAEPropData];
    assert(sd_login_event(event));
    SDShake gesture = {0};
    for (int i=0;i<8;i++) assert(!sd_shake(&gesture,NSMakePoint(i*100,0),i*.05,NO));
    for (int i=0;i<8;i++) assert(!sd_shake(&gesture,NSMakePoint(i*100,0),1+i*.05,YES));
    // Single back-and-forth must NOT trigger Shelf.
    SDShake one = {0};
    assert(!sd_shake(&one, NSMakePoint(0,0), 1.0, YES));
    assert(!sd_shake(&one, NSMakePoint(60,0), 1.1, YES));
    assert(!sd_shake(&one, NSMakePoint(0,0), 1.2, YES));
    // Real shake (>= 2 full reversals) triggers Shelf.
    BOOL show = NO;
    for (int i=0;i<6;i++) show |= sd_shake(&gesture,NSMakePoint(i%2?700:620,0),1.4+i*.05,YES);
    assert(show);
    NSString *suite = NSUUID.UUID.UUIDString;
    NSUserDefaults *store = [[NSUserDefaults alloc] initWithSuiteName:suite];
    assert(!sd_profile_add(store,@"",@"Test",@"/tmp"));
    assert(sd_profile_add(store,@"Example",@"Test",@"/tmp"));
    assert(!sd_profile_add(store,@"Example",@"Duplicate",@"/tmp/"));
    assert(sd_profile_add(store,@"Example",@"Work",@"/var"));
    NSArray *profiles = sd_profiles(store,NO);
    assert(profiles.count==2);
    sd_profile_remove(store,profiles.firstObject[@"id"]);
    assert(sd_profiles(store,NO).count==1);
    [store removePersistentDomainForName:suite];
    assert([sd_theme_command(2) containsString:@"true"] && !sd_theme_command(0));
}
