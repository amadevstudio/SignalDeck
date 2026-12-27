#import "quota.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        NSArray<SDQuotaWindow *> *a=sd_parse_usage(@"codex", @"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":73,\"windowDurationMins\":300,\"resetsAt\":1798410583},\"secondary\":{\"usedPercent\":0,\"windowDurationMins\":10080}}}}");
        assert(a.count==2 && [a[0] remaining]==27 && [a[1] remaining]==100);
        assert([a[0] reset].timeIntervalSince1970==1798410583 && ![a[1] reset]);
        assert(!sd_parse_usage(@"codex",@"{\"id\":2,\"error\":{}}").count);
        NSArray<SDQuotaWindow *> *b=sd_parse_usage(@"claude",@"Current session\n██ 6% used\nResets 1:20am (Europe/Moscow)\nCurrent week (all models)\n██61%used\nResetsDec28at2pm(Europe/Moscow)\nUsage credits\n100%used");
        assert(b.count==2 && [b[0] remaining]==94 && [b[1] remaining]==39);
        assert([b[0] reset] && [b[1] reset]);
        NSArray<SDQuotaWindow *> *zero=sd_parse_usage(@"claude",@"Currentsession\n0%used\nCurrentweek(allmodels)\n26%used\nResetsJan2,2027at12pm(Europe/Moscow)");
        assert(zero.count==2 && ![zero[0] reset] && [zero[1] reset]);
        assert(!sd_parse_usage(@"claude",@"Usage credits\n100%used").count);
        NSArray<SDQuotaWindow *> *c=sd_parse_usage(@"agy",@"{\"command\":{\"data\":{\"groups\":[{\"name\":\"Gemini Models\",\"buckets\":[{\"window\":\"weekly\",\"remaining_fraction\":0.49,\"reset_time\":\"2026-12-31T16:32:37Z\"},{\"window\":\"5h\",\"remaining_fraction\":1}]}]}}}");
        assert(c.count==2 && [c[0] remaining]==49 && [c[0] reset] && ![c[1] reset]);
        NSArray<SDQuotaWindow *> *g=sd_parse_usage(@"grok",@"{\"status\":\"ok\",\"partialFailure\":null,\"period\":\"weekly\",\"usedPercent\":32,\"resetsAt\":\"2026-12-31T16:32:37Z\"}");
        assert(g.count==1 && g[0].remaining==68 && g[0].reset);
        assert(!sd_parse_usage(@"grok",@"{\"status\":\"ok\",\"partialFailure\":true,\"usedPercent\":0}").count);
        assert(!sd_parse_usage(@"codex",@"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":false},\"secondary\":null}}}").count);
        assert(!sd_parse_usage(@"claude",@"Current week (all models)\nUsage credits\n100%used").count);
        assert([sd_fetch_usage(@{@"provider":@"Unknown",@"path":@"/tmp"}).firstObject isEqual:@"Unsupported provider"]);
        assert(a[0].durationSeconds == 18000 && a[1].durationSeconds == 604800);
        assert(b[0].durationSeconds == 18000 && b[1].durationSeconds == 604800);
        assert(c[0].durationSeconds == 604800 && c[1].durationSeconds == 18000);
        SDQuotaWindow *pw = [SDQuotaWindow new];
        pw.durationSeconds = 10000;
        pw.reset = [NSDate dateWithTimeIntervalSince1970:1000 + 2500];
        double pace = sd_pace_remaining_percent(pw, [NSDate dateWithTimeIntervalSince1970:1000]);
        assert(pace > 24.9 && pace < 25.1);
        puts("Per-profile quota contracts passed");
    }
}
