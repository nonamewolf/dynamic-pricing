<div align="center">
   <img src="docs/img/logo.svg?raw=true" width=600 style="background-color:white;">
</div>

# Backend Engineering Take-Home Assignment: Dynamic Pricing Proxy

_A submission by Artem Bulyha_

Thank you for evaluating my submission. This has been a lot of fun!

## Solution TL;DR

<img src="docs/img/solution_arch_1.png?raw=true" width=600 style="background-color:white;">

At the core of this solution, there is a `cache-update-job` component - a Rake task that runs every 4 minutes 30 seconds in a separate Docker container.

This component fetches all 36 possible combinations of rates in one batch rates-update request to `rate-api`.

There are up to 6 attempts to get rates per update cycle. If the component encounters an HTTP 500, a degraded HTTP 200 (missing rates), or connection issues, a retry is attempted.

If two consecutive update cycles fail (12 failed requests total), the number of attempts per cycle drops to 1 until at least one attempt succeeds.

- **Average daily quota usage:** ~447 requests
- **Average availability:** ~99.95% (one 4m30s outage window in 6 days)

For detailed calculations and explanations for every decision, please read the next section.

## How I came up with the solution

The core requirement is clear - we need to be able to serve 10k incoming requests with valid hotel rates, each having a 5-minute TTL,
with a catch of `rate-api` having a strict 1000 r/day quota.

Rates need to be cached. But fetching a single rate at a time will result in 10,368 r/day (1 × 36 × 12 × 24), which is far beyond the quota.
Luckily, `rate-api` supports batch requests.

Looking at the rates data model, there are only 36 possible combinations of rates:

- `period`: `Summer`, `Autumn`, `Winter`, `Spring`
- `hotel`: `FloatingPointResort`, `GitawayHotel`, `RecursionRetreat`
- `room`: `SingletonRoom`, `BooleanTwin`, `RestfulKing`

4 × 3 × 3 = 36 combinations.
This means we can refresh all 36 combinations in one request every 5 minutes, which gives us 288 r/day (12 × 24).

So, at first, it looks like a classic case of a cache-aside caching strategy:

<img src="docs/img/initial_arch_1.png?raw=true" width=600 style="background-color:white;">

That is, of course, if we lived in a world where all APIs work perfectly.
In the real world, `rate-api` would have its own observability stack where we could find out what kind of responses we can expect from it.
For our case, let's create a simple load test that fires 1010 requests at the `rate-api` container and take a look at the results after running it multiple times:

<img src="docs/img/rate_api_load_test_result.png?raw=true" width=600 style="background-color:white;">

We can draw some very important conclusions here:

1. There is a ~28.4% chance of getting a faulty response from `rate-api`.
2. `rate-api` can return HTTP 200 but forget to actually include rates.
3. Quota is being burned even when we do not get rates.
4. Fetching all 36 rate combinations is possible and doesn't drain our quota any faster.
5. `rate-api` can give us a 30s+ timeout.

**First of all, our main action item here is to go talk to the `rate-api` team.** We know that it's owned by one of our teams.
So the main goal here is to try to work with them so we can improve the `rate-api` contract. It shouldn't return HTTP 200 with missing rates.
It shouldn't burn our quota if we don't get rates either. How can we improve its availability? Current numbers are looking bleak.

At this point, it is clear that we need a retry mechanism for our rates refresh.
But with `rate-api` having a ~28.4% chance of returning a faulty response, sometimes it can take a couple of retries to get rates.

Retries == latency.

**In my opinion, when you sell things to people on the internet, a smooth user experience is very important.**
So I have decided to remove the burden of latency from the user. For that, we need to extract the rates refresh logic into a scheduled job
that will refresh rates before they expire.

Where should we execute this job? Doing it in-process in `dynamic-pricing` is a bad idea:

- ActiveJob or anything else executed inside Puma will be executed in multiple threads. This will potentially result in the thundering herd problem, quickly exhausting our quota.
- What if the `dynamic-pricing` container scales up to multiple instances? We would be wasting machine resources, e.g. CPU usage.

While the first problem can be mitigated with a Redis lock, in my opinion there is a better solution for both issues.
Therefore, I have decided to extract the rates refresh job into a separate container and point the `dynamic-pricing` service to Redis only.

Next, let's refine the retry mechanism:
P(full-cycle failure) = p⁶ = 0.284⁶ = 0.052%. With 320 cycles/day, we can expect roughly 0.17 outage windows per day → once per 6 days.
This brings our availability to 99.95% while giving our customers the best possible latency. Not bad at all!
It is worth noting that attempts are spaced with an increasing backoff.

What about our quota usage? Of course, having to retry every single request and exhausting our quota is astronomically improbable.
On average, we need 1.4 attempts to receive a successful response, making our average quota usage around 320 × 1.4 ≈ 447 requests/day.

There is one more safeguard we need to introduce. Real-life outages do not follow probability and can last hours.
In this case, if we have 2 or more consecutive failed cycles (12 failed requests total), let's reduce the number of attempts per cycle to 1 until `rate-api` becomes healthy again and gives us at least 1 healthy response.

Now we need to improve our logging and add some tests that reflect our edge cases, and we are good.

## Build, run & test

Build and start the whole stack (`rate-api`, Redis, the `dynamic-pricing` API, and the `cache-update-job`):

```bash
docker compose up -d --build
```

The cache warms up ~10 seconds after boot - the refresh job runs immediately on start, not after the first interval.

Request a rate:

```bash
curl 'http://localhost:3000/api/v1/pricing?period=Summer&hotel=FloatingPointResort&room=SingletonRoom'
# => {"rate":"41600"}
```

Run the tests:

```bash
docker compose exec interview-dev ./bin/rails test
```

## AI Usage Disclosure & Setup

I use Claude Code (Fable 5 / Opus 4.8) for the following:

1. Generate Ruby code.
2. Generate Ruby tutorials / explain Ruby concepts.
3. Analyze architectural decisions.
4. Analyze logs / load-test results.

**My workflow:** the architectural decisions are mine, most of the Ruby code is Claude's.
Every design decision in this README started as my proposal and was stress-tested in discussion - corrections went in both directions.
I do not submit code I cannot explain and defend. 
