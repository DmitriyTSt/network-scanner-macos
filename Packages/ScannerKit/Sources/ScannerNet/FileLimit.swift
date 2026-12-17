import Darwin

/// Предел открытых файлов процесса. У приложения, запущенного не из терминала, он 256 (docs/scanning.md §2).
public enum FileLimit {
    /// Поднимает мягкий предел, не выше жёсткого.
    public static func raise(to wanted: rlim_t = 4096) {
        var limit = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &limit) == 0, limit.rlim_cur < wanted else { return }
        limit.rlim_cur = min(wanted, limit.rlim_max)
        setrlimit(RLIMIT_NOFILE, &limit)
    }
}
