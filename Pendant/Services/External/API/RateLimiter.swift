import Foundation

/// A token bucket per key (an app): `capacity` requests at once, refilled at `rate` per second. Pure and clock-injected for tests.
struct RateLimiter {
    let capacity: Double
    let rate: Double
    private var buckets: [String: (tokens: Double, at: Date)] = [:]

    init(capacity: Double = 10, rate: Double = 10) {
        self.capacity = capacity
        self.rate = rate
    }

    /// Takes one token: nil when allowed, otherwise the seconds to wait.
    mutating func take(_ key: String, now: Date = Date()) -> Double? {
        var bucket = buckets[key] ?? (capacity, now)
        bucket.tokens = min(capacity, bucket.tokens + max(now.timeIntervalSince(bucket.at), 0) * rate)
        bucket.at = now
        if bucket.tokens >= 1 {
            bucket.tokens -= 1
            buckets[key] = bucket
            return nil
        }
        buckets[key] = bucket
        return (1 - bucket.tokens) / rate
    }
}
