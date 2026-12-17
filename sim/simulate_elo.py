#!/usr/bin/env python3
"""HNS Elo simulation for the current setup (hns2 / JCA-based ratings).

Mirrors hns/ratings.as, player.as (hnsSelectHunters / hnsAssignRoles) and
round.as (dominance-margin scoreAlpha):
  * OpenSkill / Weng-Lin Bradley-Terry, one combined mu/sigma per player
  * team strength = sum(mu); team sigma^2 = sum(sigma^2)
  * auto teams: exactly hns_seekers hunters chosen to get predicted
    winChance closest to 50% (ties: fewest hunts this match, then random)
  * rated rounds: auto teams on, no bots, >= 3 players, both teams present
  * round score: hunters' dominance score in [0, 1], hiders get 1 - score
  * display ELO = rint(((mu - 3 sigma) - (baseline - 3*RATING_SIGMA)) * 4)

The round outcome ground truth is our own plausible player-behaviour model
(not part of the gametype): each player has a latent skill; a round has
form/luck noise; every hider has an exponential "time to be found" whose
hazard rises with the hunter's skill and falls with the hider's. All hiders
must be found before the timer for the hunter to win. This gives a dominance
score matching the gametype's formula.

Run: python3 simulate_elo.py
"""
import math
import random
import statistics
from dataclasses import dataclass
from itertools import combinations

# ---- constants from hns/ratings.as ----------------------------------------
RATING_MU = 25.0
RATING_SIGMA = RATING_MU / 3.0
RATING_BETA = RATING_MU / 6.0
RATING_TAU = RATING_MU / 300.0
RATING_KAPPA = 0.0001
RATING_DISPLAY_SCALE = 4.0
RATING_CONSERVATIVE_SIGMAS = 3.0
RATING_UPDATE_WEIGHT = 0.5
RATING_MIN_PLAYERS = 3

# game settings (hns.cfg / main.as)
HNS_SEEKERS = 1
SCORE_LIMIT = 5  # g_scorelimit

# ---- true behaviour model variables (assumed, not part of the gametype) ---
FORM_SD = 2.0          # per-round form/luck noise on effective skill (mu units)
BASE_KILL_PROB = 0.45  # 1v1 equal-skill chance a hider is found within the round
SKILL_GAIN = 0.07      # hazard multiplier per mu of (hunter - hider) effective skill
LAMBDA0 = -math.log(1.0 - BASE_KILL_PROB)


@dataclass
class PlayerRating:
    steam_id: str
    name: str = ""
    mu: float = RATING_MU
    sigma: float = RATING_SIGMA
    rounds: int = 0


class RatingSystem:
    def __init__(self):
        self.players = {}  # steam_id -> PlayerRating
        self.participants = []
        self.baseline = RATING_MU
        self.rated = False
        self.unrated_reason = ""

    # -- persistence / baseline -------------------------------------------
    def load(self):
        # script reloads on each map change: only ratings saved by a rated round exist.
        # A brand new player created in an unrated round has rounds == 0 -> not on disk.
        for sid in [s for s, r in self.players.items() if r.rounds == 0]:
            del self.players[sid]
        self.update_baseline()

    def update_baseline(self):
        total = 0.0
        count = 0
        for r in self.players.values():
            if r.rounds > 0:
                total += r.mu
                count += 1
        self.baseline = total / count if count > 0 else RATING_MU

    def find(self, steam_id):
        return self.players.get(steam_id) if steam_id else None

    def find_or_create(self, steam_id, name):
        if not steam_id:
            return None
        r = self.players.get(steam_id)
        if r is None:
            r = PlayerRating(steam_id=steam_id, name=name, mu=self.baseline,
                             sigma=RATING_SIGMA, rounds=0)
            self.players[steam_id] = r
        r.name = name
        return r

    # -- helpers -----------------------------------------------------------
    def mu_of(self, sid):
        r = self.find(sid)
        return self.baseline if r is None else r.mu

    def sigma_sq_of(self, sid):
        r = self.find(sid)
        sigma = RATING_SIGMA if r is None else r.sigma
        return sigma * sigma

    def team_mu(self, sids):
        return sum(self.mu_of(s) for s in sids)

    def team_sigma_sq(self, sids):
        return sum(self.sigma_sq_of(s) for s in sids)

    @staticmethod
    def win_chance(mu_a, s_a, mu_b, s_b):
        c = math.sqrt(s_a + s_b + 2.0 * RATING_BETA * RATING_BETA)
        return 1.0 / (1.0 + math.exp((mu_b - mu_a) / c))

    def exact_display_value(self, r):
        conservative = r.mu - RATING_CONSERVATIVE_SIGMAS * r.sigma
        new_player = self.baseline - RATING_CONSERVATIVE_SIGMAS * RATING_SIGMA
        return (conservative - new_player) * RATING_DISPLAY_SCALE

    def display_value(self, r):
        x = self.exact_display_value(r)
        return int(x - 0.5) if x < 0 else int(x + 0.5)

    # -- round lifecycle ---------------------------------------------------
    def round_started(self, participants, auto_teams=True, has_bot=False):
        self.participants = []
        self.rated = False
        self.unrated_reason = ""
        count_alpha = count_beta = rated_count = 0
        for p in participants:
            rating = None
            if not p.get("isBot", False):
                rating = self.find_or_create(p["steamId"], p["name"])
                if rating is not None:
                    rated_count += 1
            if p["team"] == "ALPHA":
                count_alpha += 1
            else:
                count_beta += 1
            self.participants.append({
                "team": p["team"], "steamId": p["steamId"],
                "rating": rating,
            })
        count = count_alpha + count_beta
        if not auto_teams:
            self.unrated_reason = "auto teams off"
        elif has_bot:
            self.unrated_reason = "bots in round"
        elif count < RATING_MIN_PLAYERS:
            self.unrated_reason = f"needs {RATING_MIN_PLAYERS}+ players"
        elif count_alpha == 0 or count_beta == 0:
            self.unrated_reason = "needs hunters and hiders"
        elif rated_count == 0:
            self.unrated_reason = "no rated players"
        else:
            self.rated = True

    def round_finished(self, score_alpha):
        if not self.participants:
            return False
        if not self.rated:
            self.participants = []
            return False
        score_alpha = max(0.0, min(1.0, score_alpha))

        team_mu = {"ALPHA": 0.0, "BETA": 0.0}
        team_sigma_sq = {"ALPHA": 0.0, "BETA": 0.0}
        rated_count = {"ALPHA": 0, "BETA": 0}
        for p in self.participants:
            r = p["rating"]
            if r is not None:
                team_mu[p["team"]] += r.mu
                team_sigma_sq[p["team"]] += r.sigma * r.sigma + RATING_TAU * RATING_TAU
                rated_count[p["team"]] += 1
            else:
                team_mu[p["team"]] += self.baseline
                team_sigma_sq[p["team"]] += RATING_SIGMA * RATING_SIGMA

        if (team_sigma_sq["ALPHA"] == 0 or team_sigma_sq["BETA"] == 0 or
                rated_count["ALPHA"] + rated_count["BETA"] == 0):
            self.participants = []
            return False

        c = math.sqrt(team_sigma_sq["ALPHA"] + team_sigma_sq["BETA"] +
                      2.0 * RATING_BETA * RATING_BETA)
        p_alpha = self.win_chance(team_mu["ALPHA"], team_sigma_sq["ALPHA"],
                                  team_mu["BETA"], team_sigma_sq["BETA"])
        omega = {}
        delta = {}
        for t in ("ALPHA", "BETA"):
            p = p_alpha if t == "ALPHA" else 1.0 - p_alpha
            score = score_alpha if t == "ALPHA" else 1.0 - score_alpha
            gamma = math.sqrt(team_sigma_sq[t]) / c
            omega[t] = team_sigma_sq[t] / c * (score - p)
            delta[t] = gamma * team_sigma_sq[t] / (c * c) * p * (1.0 - p)

        for p in self.participants:
            r = p["rating"]
            if r is None:
                continue
            sigma_sq = r.sigma * r.sigma + RATING_TAU * RATING_TAU
            share = sigma_sq / team_sigma_sq[p["team"]]
            r.mu += RATING_UPDATE_WEIGHT * share * omega[p["team"]]
            shrink = 1.0 - RATING_UPDATE_WEIGHT * share * delta[p["team"]]
            if shrink < RATING_KAPPA:
                shrink = RATING_KAPPA
            r.sigma = math.sqrt(sigma_sq * shrink)
            r.rounds += 1
        self.participants = []
        return True


# ---- role selection (hnsSelectHunters, exhaustive branch) -----------------
def choose_hunters(pool, k, ratings, hunt_counts, rng):
    n = len(pool)
    is_hunter = {sid: False for sid in pool}
    if k < 1 or k >= n:
        return is_hunter
    mus = [ratings.mu_of(sid) for sid in pool]
    sigmas = [ratings.sigma_sq_of(sid) for sid in pool]
    total_mu = sum(mus)
    total_sigma = sum(sigmas)

    best_gap = -1.0
    best_priority = 0
    best_random = 0
    best_idx = tuple(range(k))
    for comb in combinations(range(n), k):
        mu_h = sum(mus[i] for i in comb)
        s_h = sum(sigmas[i] for i in comb)
        priority = sum(hunt_counts.get(pool[i], 0) for i in comb)
        p = RatingSystem.win_chance(mu_h, s_h, total_mu - mu_h, total_sigma - s_h)
        gap = abs(p - 0.5) * 200.0
        r = rng.getrandbits(31)
        better = False
        if best_gap < 0.0:
            better = True
        elif gap < best_gap - 0.05:
            better = True
        elif gap <= best_gap + 0.05:
            if priority < best_priority:
                better = True
            elif priority == best_priority and r < best_random:
                better = True
        if better:
            best_gap = gap
            best_priority = priority
            best_random = r
            best_idx = comb
    for i in best_idx:
        is_hunter[pool[i]] = True
    return is_hunter


# ---- ground truth round outcome --------------------------------------------
def simulate_round_outcome(rng, hunter_skill, hider_skills, score_mode="dominance"):
    m = len(hider_skills)
    eff_h = hunter_skill + rng.gauss(0.0, FORM_SD)
    kill_times = []
    for sj in hider_skills:
        eff_j = sj + rng.gauss(0.0, FORM_SD)
        lam = LAMBDA0 * math.exp(SKILL_GAIN * (eff_h - eff_j))
        u = rng.random()
        while u <= 1e-12:
            u = rng.random()
        kill_times.append(-math.log(u) / lam)
    all_killed = all(t <= 1.0 for t in kill_times)
    if all_killed:
        winner = "ALPHA"
        elapsed = max(kill_times)
        score_alpha = 0.75 + 0.25 * max(0.0, min(1.0, 1.0 - elapsed))
    else:
        winner = "BETA"
        survivors = sum(1 for t in kill_times if t > 1.0)
        frac = survivors / m
        score_alpha = 1.0 - (0.75 + 0.25 * frac)
    if score_mode == "binary":
        score_alpha = 1.0 if winner == "ALPHA" else 0.0
    return winner, score_alpha


@dataclass
class Player:
    steam_id: str
    name: str
    true_skill: float
    activity: float = 1.0


def new_stats():
    return {
        "matches": 0, "rated_matches": 0, "rounds": 0, "rated_rounds": 0,
        "unrated_rounds": 0, "no_contest_rounds": 0,
        "round_winner_counts": {"ALPHA": 0, "BETA": 0},
        "score_alpha_sum": 0.0, "pred_sum": 0.0, "pred_n": 0,
        "rated_alpha_wins": 0, "rated_score_sum": 0.0,
        "by_size": {}, "player": {}, "match_rounds": [],
        "unrated_reasons": {},
    }


def player_stats_entry(stats, sid):
    return stats["player"].setdefault(sid, {
        "hunts": 0, "hunter_wins": 0, "hunter_rounds": 0,
        "hider_rounds": 0, "hider_wins": 0,
    })


def simulate_match(rng, roster, players_by_id, skills, names, ratings, stats,
                   hns_seekers=HNS_SEEKERS, auto_teams=True, score_mode="dominance"):
    has_bot = any(sid.startswith("BOT:") for sid in roster)
    hunt_counts = {sid: 0 for sid in roster}
    team_score = {"ALPHA": 0, "BETA": 0}
    rounds_in_match = 0
    rated_this_match = False

    while team_score["ALPHA"] < SCORE_LIMIT and team_score["BETA"] < SCORE_LIMIT:
        rounds_in_match += 1
        if rounds_in_match > 60:
            break  # safety
        pool = list(roster)
        n = len(pool)
        if n < 2:
            stats["no_contest_rounds"] += 1
            # a 1-player "round" is a no-contest draw; no team score -> break to avoid a loop
            break
        k = max(1, min(hns_seekers, 4, n - 1))
        is_hunter = choose_hunters(pool, k, ratings, hunt_counts, rng)
        hunters = [sid for sid in pool if is_hunter[sid]]
        hiders = [sid for sid in pool if not is_hunter[sid]]
        for sid in hunters:
            hunt_counts[sid] += 1

        participants = []
        for idx, sid in enumerate(roster):
            team = "ALPHA" if sid in hunters else "BETA"
            participants.append({
                "team": team, "steamId": "" if sid.startswith("BOT:") else sid,
                "name": names.get(sid, "bot"), "playerNum": idx,
                "isBot": sid.startswith("BOT:"),
            })
        ratings.round_started(participants, auto_teams=auto_teams, has_bot=has_bot)

        # predicted chance shown in chat uses the same current ratings; includes all
        # participants (bots/unrated count as average). Only relevant for 1 hunter.
        pred_p_alpha = None
        if len(hunters) == 1:
            mh = ratings.team_mu(hunters)
            sh = ratings.team_sigma_sq(hunters)
            md = ratings.team_mu(hiders)
            sd = ratings.team_sigma_sq(hiders)
            if sh > 0 and sd > 0:
                pred_p_alpha = RatingSystem.win_chance(mh, sh, md, sd)

        # true outcome
        h_skill = sum(skills.get(s, 25.0) for s in hunters) / len(hunters)
        h_skills = [skills.get(s, 25.0) for s in hiders]
        winner, score_alpha = simulate_round_outcome(rng, h_skill, h_skills, score_mode)

        team_score[winner] += 1
        updated = ratings.round_finished(score_alpha)
        rated_this_match = rated_this_match or updated

        stats["rounds"] += 1
        if ratings.rated or updated:
            stats["rated_rounds"] += 1
        else:
            stats["unrated_rounds"] += 1
            stats["unrated_reasons"][ratings.unrated_reason] = \
                stats["unrated_reasons"].get(ratings.unrated_reason, 0) + 1
        stats["round_winner_counts"][winner] += 1
        stats["score_alpha_sum"] += score_alpha
        if updated:
            stats["rated_alpha_wins"] += 1 if winner == "ALPHA" else 0
            stats["rated_score_sum"] += score_alpha
        if updated and pred_p_alpha is not None:
            stats["pred_sum"] += pred_p_alpha
            stats["pred_n"] += 1
            mcount = len(hiders)
            b = stats["by_size"].setdefault(mcount, [0, 0, 0.0, 0.0])
            b[0] += 1 if winner == "ALPHA" else 0
            b[1] += 1
            b[2] += pred_p_alpha
            b[3] += score_alpha
        for sid in roster:
            st = player_stats_entry(stats, sid)
            if sid in hunters:
                st["hunts"] += 1
                st["hunter_rounds"] += 1
                if winner == "ALPHA":
                    st["hunter_wins"] += 1
            else:
                st["hider_rounds"] += 1
                if winner == "BETA":
                    st["hider_wins"] += 1

    stats["matches"] += 1
    if rated_this_match:
        stats["rated_matches"] += 1
    stats["match_rounds"].append(rounds_in_match)
    return team_score


def snapshot(players, ratings):
    snap = {}
    for p in players:
        r = ratings.find(p.steam_id)
        if r is not None:
            snap[p.steam_id] = ratings.display_value(r)
    return snap


def pearson(xs, ys):
    n = len(xs)
    mx = sum(xs) / n
    my = sum(ys) / n
    num = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    dx = math.sqrt(sum((x - mx) ** 2 for x in xs))
    dy = math.sqrt(sum((y - my) ** 2 for y in ys))
    return num / (dx * dy) if dx and dy else 0.0


def print_report(title, players, ratings, stats, snapshots=None, order=None):
    print("=" * 82)
    print(title)
    print("=" * 82)
    print(f"matches: {stats['matches']} (rated {stats['rated_matches']})   rounds: {stats['rounds']}   "
          f"rated rounds: {stats['rated_rounds']}   unrated rounds: {stats['unrated_rounds']}")
    if stats["match_rounds"]:
        print(f"avg rounds/match: {statistics.mean(stats['match_rounds']):.2f}   "
              f"hunter (ALPHA) round win rate: "
              f"{stats['round_winner_counts']['ALPHA']/max(1,stats['rounds']):.3f}   "
              f"mean scoreAlpha: {stats['score_alpha_sum']/max(1,stats['rounds']):.3f}")
    if stats["pred_n"]:
        print(f"mean predicted hunter win chance: {stats['pred_sum']/stats['pred_n']:.4f} "
              f"(actual rated-round hunter win rate "
              f"{stats['rated_alpha_wins']/max(1,stats['rated_rounds']):.4f}; "
              f"mean rated scoreAlpha {stats['rated_score_sum']/max(1,stats['rated_rounds']):.3f})")
    if stats["unrated_reasons"]:
        print("unrated reasons:", dict(sorted(stats["unrated_reasons"].items())))
    print()
    print(f"{'name':<10}{'true':>7}{'mu':>10}{'sigma':>8}{'rounds':>8}{'ELO':>7}"
          f"{'hunts':>7}{'huntW%':>8}{'hideW%':>8}")
    rows = []
    plist = order if order is not None else sorted(players, key=lambda p: -p.true_skill)
    for p in plist:
        r = ratings.find(p.steam_id)
        if r is None:
            print(f"{p.name:<10}{p.true_skill:>7.1f}{'--':>10}{'--':>8}{'--':>8}{'--':>7}")
            continue
        st = stats["player"].get(p.steam_id, {})
        elo = ratings.display_value(r)
        hw = 100.0 * st.get("hunter_wins", 0) / max(1, st.get("hunter_rounds", 0))
        dw = 100.0 * st.get("hider_wins", 0) / max(1, st.get("hider_rounds", 0))
        rows.append((p.name, p.true_skill, r.mu, elo))
        print(f"{p.name:<10}{p.true_skill:>7.1f}{r.mu:>10.3f}{r.sigma:>8.3f}{r.rounds:>8}"
              f"{elo:>7}{st.get('hunts',0):>7}{hw:>8.1f}{dw:>8.1f}")
    if len(rows) >= 3:
        xs = [r[1] for r in rows]
        mu = [r[2] for r in rows]
        elo = [r[3] for r in rows]
        print(f"\nPearson true skill vs mu: {pearson(xs, mu):.3f}   vs ELO: {pearson(xs, elo):.3f}")
        print(f"ELO range: {min(elo)} .. {max(elo)} (spread {max(elo)-min(elo)})   "
              f"mu range: {min(mu):.2f} .. {max(mu):.2f}")
    if snapshots:
        print("\nSnapshots (match: name=ELO):")
        for m, snap in snapshots:
            vals = []
            for p in plist:
                if p.steam_id in snap:
                    vals.append(f"{p.name}={snap[p.steam_id]}")
            print(f"  {m:>3}: " + " ".join(vals))
    if stats["by_size"]:
        print("\nBy number of hiders:")
        print(f"{'hiders':>6}{'n':>8}{'actual hunter win%':>21}{'predicted%':>12}{'mean scoreAlpha':>17}")
        for k in sorted(stats["by_size"]):
            wins, n, psum, ssum = stats["by_size"][k]
            print(f"{k:>6}{n:>8}{100*wins/n:>21.2f}{100*psum/n:>12.2f}{ssum/n:>17.3f}")
    print()


# ---- scenarios --------------------------------------------------------------
def scenario_regular(seed=20261217, matches=500, score_mode="dominance"):
    rng = random.Random(seed)
    players = [
        Player("1", "Newbie", 19.0),
        Player("2", "Casual1", 22.0),
        Player("3", "Casual2", 23.5),
        Player("4", "Avg1", 25.0),
        Player("5", "Avg2", 25.5),
        Player("6", "Good", 27.0),
        Player("7", "Great", 29.5),
        Player("8", "Pro", 33.0),
    ]
    skills = {p.steam_id: p.true_skill for p in players}
    names = {p.steam_id: p.name for p in players}
    ratings = RatingSystem()
    stats = new_stats()
    roster = [p.steam_id for p in players]
    snapshots = []
    ratings.load()
    for m in range(1, matches + 1):
        simulate_match(rng, roster, None, skills, names, ratings, stats, score_mode=score_mode)
        ratings.load()  # map change between matches -> script reload -> baseline recomputed
        if m in (1, 10, 25, 50, 100, 200, 300, 400, 500):
            snapshots.append((m, snapshot(players, ratings)))
    return players, ratings, stats, snapshots


def scenario_public(seed=20261218, matches=500, score_mode="dominance"):
    rng = random.Random(seed)
    # 16 players: skills around a realistic pub spread, with different activity rates
    raw = [
        ("RegularA", 0.80, 24.5), ("RegularB", 0.75, 26.0), ("RegularC", 0.70, 22.0),
        ("RegularD", 0.65, 28.5), ("RegularE", 0.60, 25.0), ("RegularF", 0.55, 20.5),
        ("CasualA", 0.45, 27.5), ("CasualB", 0.40, 23.0), ("CasualC", 0.38, 25.5),
        ("CasualD", 0.35, 30.0), ("CasualE", 0.30, 21.0), ("CasualF", 0.28, 24.0),
        ("NewbieA", 0.25, 18.0), ("NewbieB", 0.22, 20.0), ("Ringer", 0.18, 34.0),
        ("Rare", 0.10, 29.0),
    ]
    players = [Player(str(i + 1), n, s, a) for i, (n, a, s) in enumerate(raw)]
    skills = {p.steam_id: p.true_skill for p in players}
    names = {p.steam_id: p.name for p in players}
    ratings = RatingSystem()
    stats = new_stats()
    snapshots = []
    roster_sizes = {}
    ratings.load()
    for m in range(1, matches + 1):
        online = [p.steam_id for p in players if rng.random() < p.activity]
        # keep it possible to play: at least 2, at most 9 (extra players wait / don't join)
        while len(online) < 2:
            cand = rng.choice([p.steam_id for p in players if p.steam_id not in online])
            online.append(cand)
        if len(online) > 9:
            online = rng.sample(online, 9)
        roster = list(online)
        # 5% of matches have a bot in the lobby -> rounds unrated (bot plays as a hider)
        if rng.random() < 0.05 and len(roster) < 9:
            roster.append("BOT:1")
            names["BOT:1"] = "Bot"
            skills["BOT:1"] = 25.0
        roster_sizes[len(roster)] = roster_sizes.get(len(roster), 0) + 1
        simulate_match(rng, roster, None, skills, names, ratings, stats, score_mode=score_mode)
        ratings.load()
        if m in (1, 10, 25, 50, 100, 200, 300, 400, 500):
            snapshots.append((m, snapshot(players, ratings)))
    print("roster size distribution:", dict(sorted(roster_sizes.items())))
    return players, ratings, stats, snapshots


if __name__ == "__main__":
    mode = "dominance"
    p, r, st, snaps = scenario_regular(score_mode=mode)
    print_report("Scenario A: regular 8-player lobby, 500 matches, 1 hunter, auto teams (current set-up)",
                 p, r, st, snaps)
    p2, r2, st2, snaps2 = scenario_public(score_mode=mode)
    print_report("Scenario B: public server, 16-player pool with varying activity, 500 matches (current set-up)",
                 p2, r2, st2, snaps2)
    # comparison: what does the dominance margin do vs plain win/loss?
    p3, r3, st3, snaps3 = scenario_regular(score_mode="binary")
    print_report("Scenario C (comparison only): regular 8-player lobby, 500 matches, win/loss score instead of dominance margin",
                 p3, r3, st3, snaps3)
