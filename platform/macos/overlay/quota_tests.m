#import "quota.h"
#include <assert.h>

int main(void) {
    @autoreleasepool {
        NSArray<SDQuotaWindow *> *a=sd_parse_usage(@"codex", @"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":73,\"windowDurationMins\":300,\"resetsAt\":1798410583},\"secondary\":{\"usedPercent\":0,\"windowDurationMins\":10080}}}}");
        assert(a.count==2 && [a[0] remaining]==27 && [a[1] remaining]==100);
        assert([a[0] reset].timeIntervalSince1970==1798410583 && ![a[1] reset]);
        assert(!sd_parse_usage(@"codex",@"{\"id\":2,\"error\":{}}").count);
        NSArray<SDQuotaWindow *> *b=sd_parse_usage(@"claude", @"{\"rate_limits\":{\"five_hour\":{\"used_percentage\":6,\"resets_at\":1900000000},\"seven_day\":{\"used_percentage\":61,\"resets_at\":1900100000}}}");
        assert(b.count==2 && b[0].remaining==94 && b[1].remaining==39);
        assert(b[0].reset.timeIntervalSince1970==1900000000 && b[1].reset.timeIntervalSince1970==1900100000);
        NSArray<SDQuotaWindow *> *zero=sd_parse_usage(@"claude",@"{\"rate_limits\":{\"five_hour\":{\"used_percentage\":0},\"seven_day\":{\"used_percentage\":true}}}");
        assert(zero.count==1 && zero[0].remaining==100 && !zero[0].reset);
        assert(!sd_parse_usage(@"claude",@"{\"rate_limits\":{\"five_hour\":{\"used_percentage\":101}}}").count);
        assert(!sd_parse_usage(@"claude",@"Current session 5% used Current week (all models) 10% used").count);
        NSArray<SDQuotaWindow *> *sdk=sd_parse_usage(@"claude_sdk", @"{\"rate_limits_available\":true,\"rate_limits\":{\"five_hour\":{\"utilization\":0,\"resets_at\":null},\"seven_day\":{\"utilization\":30,\"resets_at\":\"2027-01-02T09:00:00+00:00\"}}}");
        assert(sdk.count==2 && sdk[0].remaining==100 && !sdk[0].reset && sdk[1].remaining==70 && sdk[1].reset);
        assert(!sd_parse_usage(@"claude_sdk", @"{\"rate_limits_available\":false,\"rate_limits\":{\"five_hour\":{\"utilization\":0}}}").count);
        assert(!sd_parse_usage(@"claude_sdk", @"{\"rate_limits_available\":true,\"rate_limits\":{\"five_hour\":{\"utilization\":true}}}").count);
        NSArray<SDQuotaWindow *> *c=sd_parse_usage(@"agy",@"{\"command\":{\"data\":{\"groups\":[{\"name\":\"Gemini Models\",\"buckets\":[{\"window\":\"weekly\",\"remaining_fraction\":0.49,\"reset_time\":\"2026-12-31T16:32:37Z\"},{\"window\":\"5h\",\"remaining_fraction\":1}]}]}}}");
        // Every provider lists the short window first, whatever order its client reports.
        assert(c.count==2 && [c[1] remaining]==49 && [c[1] reset] && ![c[0] reset]);
        assert([c[0].name isEqual:@"Gemini · 5h"] && [c[1].name isEqual:@"Gemini · week"]);
        NSArray<SDQuotaWindow *> *groups=sd_parse_usage(@"agy",@"{\"command\":{\"data\":{\"groups\":[{\"name\":\"Gemini Models\",\"buckets\":[{\"window\":\"monthly\",\"remaining_fraction\":1},{\"window\":\"weekly\",\"remaining_fraction\":1},{\"window\":\"5h\",\"remaining_fraction\":1}]},{\"name\":\"Claude and GPT models\",\"buckets\":[{\"window\":\"weekly\",\"remaining_fraction\":1},{\"window\":\"5h\",\"remaining_fraction\":1}]}]}}}");
        assert([[groups valueForKey:@"name"] isEqual:(@[@"Gemini · 5h",@"Gemini · week",@"Gemini · monthly",@"Claude/GPT · 5h",@"Claude/GPT · week"])]);
        NSArray<SDQuotaWindow *> *swapped=sd_parse_usage(@"codex", @"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":1,\"windowDurationMins\":10080},\"secondary\":{\"usedPercent\":2,\"windowDurationMins\":300}}}}");
        assert([[swapped valueForKey:@"name"] isEqual:(@[@"5 h",@"Week"])]);
        NSArray<SDQuotaWindow *> *g=sd_parse_usage(@"grok",@"{\"status\":\"ok\",\"partialFailure\":null,\"period\":\"weekly\",\"usedPercent\":32,\"resetsAt\":\"2026-12-31T16:32:37Z\"}");
        assert(g.count==1 && g[0].remaining==68 && g[0].reset);
        assert(!sd_parse_usage(@"grok",@"{\"status\":\"ok\",\"partialFailure\":true,\"usedPercent\":0}").count);
        assert(!sd_parse_usage(@"codex",@"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":false},\"secondary\":null}}}").count);
        assert(!sd_parse_usage(@"claude",@"Current week (all models)\nUsage credits\n100%used").count);
        assert([sd_fetch_usage(@{@"provider":@"Unknown",@"path":@"/tmp"}).firstObject isEqual:@"Unsupported provider"]);
        assert(a[0].durationSeconds == 18000 && a[1].durationSeconds == 604800);
        // Panel rows are text split on | tab and newline: a name with one of them
        // would shift the columns and show a wrong percentage.
        SDQuotaWindow *split=sd_parse_usage(@"agy",@"{\"command\":{\"data\":{\"groups\":[{\"name\":\"A|B\\tC\\nD\",\"buckets\":[{\"window\":\"5h\",\"remaining_fraction\":1}]}]}}}").firstObject;
        assert([split.name isEqual:@"A B C D · 5h"]);
        // Found by fuzzing: such a length used to be saved and then made the whole
        // cached entry unreadable after a restart. It means "unknown", not a duration.
        for (NSString *mins in @[@"-300",@"0",@"1e308"]) {
            SDQuotaWindow *w=sd_parse_usage(@"codex",[NSString stringWithFormat:@"{\"id\":2,\"result\":{\"rateLimits\":{\"primary\":{\"usedPercent\":1,\"windowDurationMins\":%@}}}}",mins]).firstObject;
            assert(w.durationSeconds==0 && [w.name isEqual:@"Primary"]);
        }
        assert(b[0].durationSeconds == 18000 && b[1].durationSeconds == 604800);
        assert(c[0].durationSeconds == 18000 && c[1].durationSeconds == 604800);
        SDQuotaWindow *pw = [SDQuotaWindow new];
        pw.durationSeconds = 10000;
        pw.reset = [NSDate dateWithTimeIntervalSince1970:1000 + 2500];
        double pace = sd_pace_remaining_percent(pw, [NSDate dateWithTimeIntervalSince1970:1000]);
        assert(pace > 24.9 && pace < 25.1);
        puts("Per-profile quota contracts passed");
    }
}
