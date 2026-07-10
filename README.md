<div align="center">
   <img src="docs/img/logo.svg?raw=true" width=600 style="background-color:white;">
</div>

# Backend Engineering Take-Home Assignment: Dynamic Pricing Proxy
## A submission by Artem Bulyha.
Thank you for evaluating my submission. This has been a lot of fun! 

## Solution explanation 
<img src="docs/img/solution_arch_1.png?raw=true" width=600 style="background-color:white;">

At the core of this solution, there is a `cache-update-job` component, which is a Rake task that runs every 4 minutes 30 seconds in a separate Docker container.
<br />
This component fetches all possible 36 combinations of rates in one batch rates update request to `rate-api`.
<br />
There are 6 attempts to get rates per update cycle. If the component encounter HTTP500, degraded HTTP200(missing rates), or connection issues a retry is attempted. 
<br /> 
If two consecutive update cycles are failed(12 failed requests total), the number of retries per cycle drops to 1 until at least one successful attempt. 

**Average daily quota usage**: ~447 requests
**Average availability**: ~99.95% (one 4m30s outage window in 6 days)

For detailed calculations and explanations for every decision please read the next section.

## How I came up with the solution 
The core requirement is clear - we need to be able to serve 10k incoming requests with valid hotel rates, each having a 5 minute TTL,
with a catch of `rate-api` having a strict 1000r/day daily quota. 

Rates need to be cached. But fetching a single rate will result into 10368 r/day (1x36x12x24) which is far beyond the quota.
Luckily, `rate-api` supports batch requests. 

<br />
Looking at the Rates data model, there are only 36 possible combinations of rates:
```json
- `period`: `Summer`, `Autumn`, `Winter`, `Spring`
- `hotel`: `FloatingPointResort`, `GitawayHotel`, `RecursionRetreat`
- `room`: `SingletonRoom`, `BooleanTwin`, `RestfulKing`
```
4x3x3 = 36 combinations.
Which means we can refresh all 36 combinations in one request every 5 minutes which gives us 288r/day (12*24).

So, at first, it looks like a classic case of a cache-aside caching strategy:
<br />
<img src="docs/img/initial_arch_1.png?raw=true" width=600 style="background-color:white;">

That is, of course, if we live in a real world where all APIs work perfectly. 
In a real world, `rate-api` would have it's own observability stack where we could find out what kind of responses we can expect from it.
For our case, let's create a simple load test that fires 1010 request at the `rate-api` container and take a look at the results after running it multiple times:
<br />
<img src="docs/img/rate_api_load_test_result.png?raw=true" width=600 style="background-color:white;">

We can draw some very important conclusions here:
1. There is a ~28.4% chance of getting a faulty response from `rate-api`.
2. `rate-api` can return HTTP200 but forget to actually include rates.
3. Quota is being burned even when do not get rates.
4. Fetching all 36 rate combinations is possible and doesn't drain our quota any faster.
5. `rate-api` can give us a 30s+ timeout. 

**First of all, our main action item here is to go talk to the `rate-api` team.** We know that it's owned by one of our teams. 
So the main goal here is to try to influence them and talk to them so we can improve the `rate-api` contract. It shouldn't return HTTP200 with missing rates.
It shouldn't burn our quota if we don't get rates either. How can we improve it's availability? Current numbers are looking bleak. 

At this point, it is clear that we need a retry mechanism for our rates refresh. 
But with `rate-api` having a ~28.4% chance of returning a faulty response, sometimes it can get a couple of retries to get rates.
retries == latency.
**In my opinion, when you sell things to people on the internet, smooth user experience is very important.** 
So I have decided to remove the burden of latency from the user. For that we need to extract the rates refresh logic into a scheduled job, 
that will refresh rates before they expire. 
Where should we execute this job? 
Doing it in the `dynamic-pricing` in-process is a bad idea:
- ActiveJob or anything else executed inside Puma will be executed in multiple threads. This will potentially result in the thundering herd problem quickly exhausting our quota. 
- What if `dynamic-pricing` container scales up to multiple instances? We would be wasting the machine resources e.g. CPU usage.

While the first problem can be mitigated with a Redis lock, in my opinion there is a better solution for both issues.
Therefore, I have decided to extract a rates refresh job in a separate container and point `dynamic-pricing` service to the Redis only.
Next, let's refine the retry mechanism:  
P(full-cycle failure) = p⁶ = 0.284⁶ = 0.052%. With 320 cycles/day, our outage window is roughly 0.17/day -> once per 6 days. 
Which brings our availability to 99.95% while giving our customers the best possible latency. Not bad at all!
It is worth noting that each attempt is being spaced by backoff. 

What about our quota usage? Of course, having to retry every single request and exhausting our quota is astronomically improbable. 
On average, we need 1.4 attempts to receive a succesful response, making our average quota usage around 320*1.4=~447 requests/day.

There is one more safeguard we need to introduce. Real-life outages do not follow probability and can last hours. 
In this case if we have 2 or more consecutive failed cycles(12 total failed requests), let's reduce the number of retries to 1 until `rate-api` becomes healthy again and gives us at least 1 health response.

Now we need to improve our logging and add some tests that reflect our edge cases and we are good. 

## AI Usage Disclosure & Setup

I use Claude Code Fable 5/Opus 4.8 for the following:
1. Generate Ruby code.
2. Generate Ruby tutorials/explain Ruby concepts.
3. Analyze architectural decisions. 
4. Analyze logs/load-test results. 

