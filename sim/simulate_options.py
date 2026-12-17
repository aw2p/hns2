#!/usr/bin/env python3
"""HNS Elo option simulations: compares fixes against the current set-up.

Options simulated (all start from the same hns2 rating code):
  selection:
    rating   - current hnsSelectHunters: hunter(s) with predicted winChance closest to 50%
    rotation - A1: pick at random among players with the fewest hunts this match
    fatigue  - A2: rating-based, but cost = gap + 10pp * hunts this match
    top3     - A3: weighted random among the 3 rating-best candidates (0.5/0.3/0.2)
  scoring:
    dominance      - current: game score in [0,1] fed to OpenSkill as the score
    binary         - C1: winner 1.0, loser 0.0
    binary_margin  - C2: C1 update, mu delta scaled by 1 + 0.3*|2*dominance-1|
  additional:
    surplus        - B1: after the team update, each hider gets eta*(survival - expected)
                     using their own survival score vs a logistic expected from rating gap
    role_split     - B3: separate Hunter and Hider OpenSkill ratings per player

Run: python3 simulate_options.py
"""
import math
import random
import statistics
from dataclasses import dataclass
from itertools import combinations

RATING_MU = 25.0
RATING_SIGMA = RATING_MU / 3.0
RATING_BETA = RATING_MU / 6.0
RATING_TAU = RATING_MU / 300.0
RATING_KAPPA = 0.0001
RATING_DISPLAY_SCALE = 4.0
RATING_CONSERVATIVE_SIGMAS = 3.0
RATING_UPDATE_WEIGHT = 0.5
RATING_MIN_PLAYERS = 3
HNS_SEEKERS = 1
SCORE_LIMIT = 5

# ground-truth behaviour model (same as the baseline simulation)
FORM_SD = 2.0
BASE_KILL_PROB = 0.45
SKILL_GAIN = 0.07
LAMBDA0 = -math.log(1.0 - BASE_KILL_PROB)

# option parameters
FATIGUE_PP = 10.0       # A2: percentage-point penalty per earlier hunt this match
TOP3_WEIGHTS = (0.5, 0.3, 0.2)  # A3
MARGIN_K = 0.3          # C2
IND_SCALE = 12.0        # B1 logistic scale (mu units)
IND_OFFSET = 0.6        # B1 equal-rating logit => expected personal score 0.646
IND_WEIGHT = 0.25       # B1 eta (mu units per round at most)
SURPLUS_SCORE_CAUGHT = 0.5  # caught at fraction f => personal score 0.5*f


def sigmoid(x):
    return 1.0 / (1.0 + math.exp(-x))


def logit(p):
    return math.log(p / (1.0 - p))


@dataclass
class PlayerRating:
    steam_id: str
    name: str = ""
    mu: float = RATING_MU
    sigma: float = RATING_SIGMA
    rounds: int = 0


class RatingSystem:
    """Single-rating or role-split OpenSkill/BT system, mirroring ratings.as."""

    def __init__(self, role_split=False):
        self.role_split = role_split
        # single rating: {sid: PlayerRating}; role split: {sid: {'H': PlayerRating, 'D': PlayerRating}}
        self.players = {}
        self.participants = []  # dicts: team, sid, rating_obj, role ('H'/'D' or None)
        self.baseline = RATING_MU
        self.baselines = {"H": RATING_MU, "D": RATING_MU}
        self.rated = False
        self.unrated_reason = ""

    # -- persistence / baseline -------------------------------------------
    def load(self):
        if self.role_split:
            for sid in list(self.players.keys()):
                d = self.players[sid]
                for role in ("H", "D"):
                    if role in d and d[role].rounds == 0:
                        del d[role]
                if not d:
                    del self.players[sid]
            for role in ("H", "D"):
                vals = [r.mu for p in self.players.values() if role in p for r in [p[role]] if r.rounds > 0]
                self.baselines[role] = sum(vals) / len(vals) if vals else RATING_MU
        else:
            for sid in [s for s, r in self.players.items() if r.rounds == 0]:
                del self.players[sid]
            vals = [r.mu for r in self.players.values() if r.rounds > 0]
            self.baseline = sum(vals) / len(vals) if vals else RATING_MU

    def baseline_for(self, role):
        if self.role_split:
            return self.baselines[role]
        return self.baseline

    def _get_role_rating(self, sid, role):
        """Existing rating object for a player in a role (or None). Bots have sid ''."""
        if not sid:
            return None
        if not self.role_split:
            return self.players.get(sid)
        return self.players.get(sid, {}).get(role)

    def find_or_create(self, sid, name, role):
        if not sid:
            return None
        if not self.role_split:
            r = self.players.get(sid)
            if r is None:
                r = PlayerRating(sid, name, self.baseline, RATING_SIGMA, 0)
                self.players[sid] = r
            r.name = name
            return r
        p = self.players.setdefault(sid, {})
        r = p.get(role)
        if r is None:
            r = PlayerRating(sid, name, self.baselines[role], RATING_SIGMA, 0)
            p[role] = r
        r.name = name
        return r

    # rating accessors used for prediction/selection (a player's rating for a role)
    def mu_role(self, sid, role):
        r = self._get_role_rating(sid, role)
        return self.baseline_for(role) if r is None else r.mu

    def sigma_sq_role(self, sid, role):
        r = self._get_role_rating(sid, role)
        sigma = RATING_SIGMA if r is None else r.sigma
        return sigma * sigma

    def mu_of(self, sid):
        return self.mu_role(sid, "D" if self.role_split else None)

    def sigma_sq_of(self, sid):
        return self.sigma_sq_role(sid, "D" if self.role_split else None)

    def hunter_mu(self, sid):
        return self.mu_role(sid, "H") if self.role_split else self.mu_of(sid)

    def hunter_sigma_sq(self, sid):
        return self.sigma_sq_role(sid, "H") if self.role_split else self.sigma_sq_of(sid)

    @staticmethod
    def win_chance(mu_a, s_a, mu_b, s_b):
        c = math.sqrt(s_a + s_b + 2.0 * RATING_BETA * RATING_BETA)
        return 1.0 / (1.0 + math.exp((mu_b - mu_a) / c))

    def predicted_hunter_chance(self, hunter, hiders):
        mh = self.hunter_mu(hunter)
        sh = self.hunter_sigma_sq(hunter)
        md = sum(self.mu_role(h, "D" if self.role_split else None) for h in hiders)
        sd = sum(self.sigma_sq_role(h, "D" if self.role_split else None) for h in hiders)
        if sh <= 0 or sd <= 0:
            return None
        return self.win_chance(mh, sh, md, sd)

    def exact_display_value(self, r, role=None):
        baseline = self.baseline_for(role)
        conservative = r.mu - RATING_CONSERVATIVE_SIGMAS * r.sigma
        new_player = baseline - RATING_CONSERVATIVE_SIGMAS * RATING_SIGMA
        return (conservative - new_player) * RATING_DISPLAY_SCALE

    def display_value(self, r, role=None):
        x = self.exact_display_value(r, role)
        return int(x - 0.5) if x < 0 else int(x + 0.5)

    # -- round lifecycle ---------------------------------------------------
    def round_started(self, participants, auto_teams=True, has_bot=False):
        self.participants = []
        self.rated = False
        self.unrated_reason = ""
        count_alpha = count_beta = rated_count = 0
        for p in participants:
            role = "H" if p["team"] == "ALPHA" else "D"
            rating = None
            if not p.get("isBot", False):
                rating = self.find_or_create(p["steamId"], p["name"], role)
                if rating is not None:
                    rated_count += 1
            if p["team"] == "ALPHA":
                count_alpha += 1
            else:
                count_beta += 1
            self.participants.append({"team": p["team"], "steamId": p["steamId"],
                                      "rating": rating, "role": role})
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

    def round_finished(self, score_alpha, dominance_score, scoring, surplus_info=None):
        """Returns True if the round was rated. surplus_info: list of (sid, survival_score)
        for hiders when the 'surplus' individual hider update is enabled."""
        if not self.participants:
            return False
        if not self.rated:
            self.participants = []
            return False

        # what score does the BT update use?
        if scoring == "dominance":
            bt_score_alpha = max(0.0, min(1.0, score_alpha))
            margin_mult = 1.0
        else:  # binary or binary_margin use win/loss in the BT update
            bt_score_alpha = 1.0 if dominance_score >= 0.5 else 0.0  # placeholder; corrected below
            # score_alpha is passed as 1.0 for alpha win, 0.0 for beta win in non-dominance modes
            bt_score_alpha = max(0.0, min(1.0, score_alpha))
            if scoring == "binary_margin":
                mult = 1.0 + MARGIN_K * abs(2.0 * dominance_score - 1.0)
                margin_mult = mult
            else:
                margin_mult = 1.0

        # ---- team totals (role-specific rating object per participant) ----
        team_mu = {"ALPHA": 0.0, "BETA": 0.0}
        team_sigma_sq = {"ALPHA": 0.0, "BETA": 0.0}
        rated_count = {"ALPHA": 0, "BETA": 0}
        for p in self.participants:
            r = p["rating"]
            role = p["role"]
            if r is not None:
                team_mu[p["team"]] += r.mu
                team_sigma_sq[p["team"]] += r.sigma * r.sigma + RATING_TAU * RATING_TAU
                rated_count[p["team"]] += 1
            else:
                team_mu[p["team"]] += self.baseline_for(role)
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
            score = bt_score_alpha if t == "ALPHA" else 1.0 - bt_score_alpha
            gamma = math.sqrt(team_sigma_sq[t]) / c
            omega[t] = team_sigma_sq[t] / c * (score - p)
            delta[t] = gamma * team_sigma_sq[t] / (c * c) * p * (1.0 - p)

        for p in self.participants:
            r = p["rating"]
            if r is None:
                continue
            sigma_sq = r.sigma * r.sigma + RATING_TAU * RATING_TAU
            share = sigma_sq / team_sigma_sq[p["team"]]
            r.mu += margin_mult * RATING_UPDATE_WEIGHT * share * omega[p["team"]]
            shrink = 1.0 - RATING_UPDATE_WEIGHT * share * delta[p["team"]]
            if shrink < RATING_KAPPA:
                shrink = RATING_KAPPA
            r.sigma = math.sqrt(sigma_sq * shrink)
            r.rounds += 1

        # ---- B1: individual survival surplus for hiders (single-rating only) ----
        if surplus_info and not self.role_split:
            # hunter's current combined rating (1 hunter in these simulations)
            hunter_sid = None
            for p in self.participants:
                if p["team"] == "ALPHA":
                    hunter_sid = p["steamId"]
            if hunter_sid:
                mu_h = self.mu_of(hunter_sid)
                for sid, s_score in surplus_info:
                    r = self.players.get(sid)
                    if r is None:
                        continue
                    mu_j = r.mu
                    expected = sigmoid(IND_OFFSET + (mu_j - mu_h) / IND_SCALE)
                    r.mu += IND_WEIGHT * (s_score - expected)

        self.participants = []
        return True


# ---- role selection ---------------------------------------------------------
def choose_hunter(pool, ratings, hunt_counts, rng, selection):
    """Returns a set with the chosen hunter. pool: list of sids. k=1 (hns_seekers=1)."""
    n = len(pool)
    if n < 2:
        return set()
    hiders_for = lambda h: [s for s in pool if s != h]

    def gap_for(h):
        p = ratings.predicted_hunter_chance(h, hiders_for(h))
        if p is None:
            return 100.0
        return abs(p - 0.5) * 200.0

    if selection == "rotation":
        min_h = min(hunt_counts.get(s, 0) for s in pool)
        eligible = [s for s in pool if hunt_counts.get(s, 0) == min_h]
        return {rng.choice(eligible)}

    gaps = {s: gap_for(s) for s in pool}

    if selection == "rating":
        # current hnsSelectHunters logic for k=1 (exhaustive over C(n,1))
        best_sid = pool[0]
        best_gap = -1.0
        best_priority = 0
        best_random = 0
        for s in pool:
            gap = gaps[s]
            priority = hunt_counts.get(s, 0)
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
                best_sid = s
        return {best_sid}

    if selection == "fatigue":
        # A2: cost = gap + FATIGUE_PP * hunts this match; ties random
        costs = {s: gaps[s] + FATIGUE_PP * hunt_counts.get(s, 0) for s in pool}
        best_cost = min(costs.values())
        tied = [s for s in pool if costs[s] <= best_cost + 1e-9]
        return {rng.choice(tied)}

    if selection == "top3":
        # A3: weighted random among the 3 rating-best candidates
        order = sorted(pool, key=lambda s: gaps[s])
        top = order[:3]
        weights = TOP3_WEIGHTS[:len(top)]
        r = rng.random() * sum(weights)
        acc = 0.0
        for s, w in zip(top, weights):
            acc += w
            if r <= acc:
                return {s}
        return {top[-1]}

    raise ValueError(selection)


# ---- simulation --------------------------------------------------------------
@dataclass
class Player:
    steam_id: str
    name: str
    true_skill: float
    activity: float = 1.0


def simulate_round_truth(rng, hunter_skill, hiders):
    """hiders: list of (sid, true_skill). Returns winner, dominance_score, hider_times."""
    m = len(hiders)
    eff_h = hunter_skill + rng.gauss(0.0, FORM_SD)
    times = []
    for sid, sj in hiders:
        eff_j = sj + rng.gauss(0.0, FORM_SD)
        lam = LAMBDA0 * math.exp(SKILL_GAIN * (eff_h - eff_j))
        u = rng.random()
        while u <= 1e-12:
            u = rng.random()
        times.append((sid, -math.log(u) / lam))
    all_killed = all(t <= 1.0 for _, t in times)
    if all_killed:
        winner = "ALPHA"
        elapsed = max(t for _, t in times)
        dominance = 0.75 + 0.25 * max(0.0, min(1.0, 1.0 - elapsed))
    else:
        winner = "BETA"
        survivors = sum(1 for _, t in times if t > 1.0)
        dominance = 1.0 - (0.75 + 0.25 * survivors / m)
    return winner, dominance, dict(times)


def new_stats():
    return {
        "matches": 0, "rated_matches": 0, "rounds": 0, "rated_rounds": 0,
        "unrated_rounds": 0, "rated_alpha_wins": 0, "rated_pred_sum": 0.0,
        "rated_dom_sum": 0.0, "pred_n": 0, "by_size": {},
        "player": {}, "match_rounds": [], "unrated_reasons": {},
    }


def player_stats_entry(stats, sid):
    return stats["player"].setdefault(sid, {
        "hunts": 0, "hunter_wins": 0, "hunter_rounds": 0,
        "hider_rounds": 0, "hider_wins": 0,
    })


def simulate_match(rng, roster, skills, names, ratings, stats, selection, scoring,
                   surplus=False, hns_seekers=HNS_SEEKERS):
    has_bot = any(sid.startswith("BOT:") for sid in roster)
    hunt_counts = {sid: 0 for sid in roster}
    team_score = {"ALPHA": 0, "BETA": 0}
    rounds_in_match = 0
    rated_this_match = False

    while team_score["ALPHA"] < SCORE_LIMIT and team_score["BETA"] < SCORE_LIMIT:
        rounds_in_match += 1
        if rounds_in_match > 60:
            break
        pool = list(roster)
        n = len(pool)
        if n < 2:
            break
        k = max(1, min(hns_seekers, 4, n - 1))
        # these simulations use hns_seekers=1
        hunters = list(choose_hunter(pool, ratings, hunt_counts, rng, selection))
        hiders = [s for s in pool if s not in hunters]
        for s in hunters:
            hunt_counts[s] += 1

        participants = []
        for idx, sid in enumerate(roster):
            team = "ALPHA" if sid in hunters else "BETA"
            participants.append({
                "team": team, "steamId": "" if sid.startswith("BOT:") else sid,
                "name": names.get(sid, "bot"), "playerNum": idx,
                "isBot": sid.startswith("BOT:"),
            })
        ratings.round_started(participants, auto_teams=True, has_bot=has_bot)
        pred_p = None
        if len(hunters) == 1:
            pred_p = ratings.predicted_hunter_chance(hunters[0], hiders)

        h_skill = sum(skills.get(s, 25.0) for s in hunters) / len(hunters)
        hider_list = [(s, skills.get(s, 25.0)) for s in hiders]
        winner, dominance, hider_times = simulate_round_truth(rng, h_skill, hider_list)
        bt_score_alpha = dominance if scoring == "dominance" else (1.0 if winner == "ALPHA" else 0.0)
        surplus_info = None
        if surplus:
            surplus_info = []
            for sid, t in hider_times.items():
                s_score = 1.0 if t > 1.0 else SURPLUS_SCORE_CAUGHT * max(0.0, min(1.0, t))
                surplus_info.append((sid, s_score))
        team_score[winner] += 1
        updated = ratings.round_finished(bt_score_alpha, dominance, scoring if scoring != "dominance" else "dominance",
                                         surplus_info=surplus_info)

        stats["rounds"] += 1
        if updated:
            stats["rated_rounds"] += 1
            stats["rated_alpha_wins"] += 1 if winner == "ALPHA" else 0
            stats["rated_dom_sum"] += dominance
            if pred_p is not None:
                stats["rated_pred_sum"] += pred_p
                stats["pred_n"] += 1
                b = stats["by_size"].setdefault(len(hiders), [0, 0, 0.0, 0.0])
                b[0] += 1 if winner == "ALPHA" else 0
                b[1] += 1
                b[2] += pred_p
                b[3] += dominance
        else:
            stats["unrated_rounds"] += 1
            stats["unrated_reasons"][ratings.unrated_reason] = \
                stats["unrated_reasons"].get(ratings.unrated_reason, 0) + 1
        if updated:
            rated_this_match = True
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


def pearson(xs, ys):
    n = len(xs)
    if n < 2:
        return 0.0
    mx = sum(xs) / n
    my = sum(ys) / n
    num = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    dx = math.sqrt(sum((x - mx) ** 2 for x in xs))
    dy = math.sqrt(sum((y - my) ** 2 for y in ys))
    return num / (dx * dy) if dx and dy else 0.0


def spearman(xs, ys):
    def ranks(v):
        order = sorted(range(len(v)), key=lambda i: v[i])
        r = [0.0] * len(v)
        i = 0
        while i < len(v):
            j = i
            while j + 1 < len(v) and v[order[j + 1]] == v[order[i]]:
                j += 1
            avg = (i + j) / 2.0 + 1.0
            for k in range(i, j + 1):
                r[order[k]] = avg
            i = j + 1
        return r
    return pearson(ranks(xs), ranks(ys))


def final_ratings(players, ratings):
    """Returns (elo_by_sid, detail_by_sid) using the role-relevant display value.
    role_split: display = hider-role ELO if the player has hider rounds else hunter-role ELO."""
    out = {}
    det = {}
    for p in players:
        if not ratings.role_split:
            r = ratings.players.get(p.steam_id)
            if r is not None:
                out[p.steam_id] = ratings.display_value(r)
                det[p.steam_id] = {"mu": r.mu, "sigma": r.sigma, "rounds": r.rounds}
        else:
            d = ratings.players.get(p.steam_id, {})
            rh = d.get("H")
            rd = d.get("D")
            if rd is not None:
                out[p.steam_id] = ratings.display_value(rd, "D")
            elif rh is not None:
                out[p.steam_id] = ratings.display_value(rh, "H")
            det[p.steam_id] = {
                "muH": rh.mu if rh else None, "sigmaH": rh.sigma if rh else None, "roundsH": rh.rounds if rh else 0,
                "muD": rd.mu if rd else None, "sigmaD": rd.sigma if rd else None, "roundsD": rd.rounds if rd else 0,
                "eloH": ratings.display_value(rh, "H") if rh else None,
                "eloD": ratings.display_value(rd, "D") if rd else None,
            }
    return out, det


def run_config(name, config, scenario="regular", matches=500, seed=None):
    if scenario == "regular":
        rng = random.Random(seed if seed is not None else 20261217)
        players = [
            Player("1", "Newbie", 19.0), Player("2", "Casual1", 22.0),
            Player("3", "Casual2", 23.5), Player("4", "Avg1", 25.0),
            Player("5", "Avg2", 25.5), Player("6", "Good", 27.0),
            Player("7", "Great", 29.5), Player("8", "Pro", 33.0),
        ]
        skills = {p.steam_id: p.true_skill for p in players}
        names = {p.steam_id: p.name for p in players}
        ratings = RatingSystem(role_split=config.get("role_split", False))
        stats = new_stats()
        roster = [p.steam_id for p in players]
        ratings.load()
        for m in range(1, matches + 1):
            simulate_match(rng, roster, skills, names, ratings, stats,
                           config["selection"], config["scoring"], config.get("surplus", False))
            ratings.load()
    else:
        rng = random.Random(seed if seed is not None else 20261218)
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
        ratings = RatingSystem(role_split=config.get("role_split", False))
        stats = new_stats()
        ratings.load()
        for m in range(1, matches + 1):
            online = [p.steam_id for p in players if rng.random() < p.activity]
            while len(online) < 2:
                cand = rng.choice([p.steam_id for p in players if p.steam_id not in online])
                online.append(cand)
            if len(online) > 9:
                online = rng.sample(online, 9)
            roster = list(online)
            if rng.random() < 0.05 and len(roster) < 9:
                roster.append("BOT:1")
                names["BOT:1"] = "Bot"
                skills["BOT:1"] = 25.0
            simulate_match(rng, roster, skills, names, ratings, stats,
                           config["selection"], config["scoring"], config.get("surplus", False))
            ratings.load()

    elo, det = final_ratings(players, ratings)
    # metrics
    included = [(p, elo[p.steam_id]) for p in players if p.steam_id in elo]
    true_vals = [p.true_skill for p, _ in included]
    elo_vals = [e for _, e in included]
    res = {
        "name": name, "config": config, "scenario": scenario, "stats": stats,
        "elo": elo, "det": det, "players": players, "ratings": ratings,
        "pearson": pearson(true_vals, elo_vals) if included else 0.0,
        "spearman": spearman(true_vals, elo_vals) if included else 0.0,
        "elo_min": min(elo_vals) if elo_vals else 0, "elo_max": max(elo_vals) if elo_vals else 0,
        "true_vals": true_vals, "elo_vals": elo_vals,
    }
    # calibration
    st = stats
    res["actual_hunter_win"] = st["rated_alpha_wins"] / max(1, st["rated_rounds"])
    res["pred_hunter_win"] = st["rated_pred_sum"] / max(1, st["pred_n"])
    res["mean_dom"] = st["rated_dom_sum"] / max(1, st["rated_rounds"])
    res["rated_rounds"] = st["rated_rounds"]
    return res


def summarize(res):
    st = res["stats"]
    hunts = [st["player"].get(p.steam_id, {}).get("hunts", 0) for p in res["players"]]
    r = res
    return (f"{r['name']:<34} rated {r['rated_rounds']:>5}  pred {100*r['pred_hunter_win']:5.1f}%  "
            f"actual {100*r['actual_hunter_win']:5.1f}%  dom {r['mean_dom']:.3f}  "
            f"ELO {r['elo_min']:>4}..{r['elo_max']:<4}  r_p {r['pearson']:.2f}  "
            f"rho {r['spearman']:.2f}  hunts {min(hunts)}..{max(hunts)}")


def detail_table(res):
    st = res["stats"]
    ratings = res["ratings"]
    lines = [f"{'name':<10}{'true':>6}{'ELO':>6}{'mu':>9}{'sig':>7}{'rounds':>7}{'hunts':>6}"
             f"{'huntW%':>8}{'hideW%':>8}"]
    if ratings.role_split:
        lines = [f"{'name':<10}{'true':>6}{'ELO_D':>7}{'muD':>8}{'sigD':>7}{'ELO_H':>7}{'muH':>8}{'sigH':>7}"
                 f"{'rD':>6}{'rH':>6}{'hunts':>6}{'huntW%':>8}"]
    for p in sorted(res["players"], key=lambda p: -p.true_skill):
        stp = st["player"].get(p.steam_id, {})
        d = res["det"].get(p.steam_id)
        if d is None:
            continue
        hw = 100.0 * stp.get("hunter_wins", 0) / max(1, stp.get("hunter_rounds", 0))
        dw = 100.0 * stp.get("hider_wins", 0) / max(1, stp.get("hider_rounds", 0))
        if ratings.role_split:
            lines.append(f"{p.name:<10}{p.true_skill:>6.1f}{d['eloD']:>7}{d['muD']:>8.2f}{d['sigmaD']:>7.2f}"
                         f"{d['eloH']:>7}{d['muH']:>8.2f}{d['sigmaH']:>7.2f}{d['roundsD']:>6}{d['roundsH']:>6}"
                         f"{stp.get('hunts',0):>6}{hw:>8.1f}")
        else:
            lines.append(f"{p.name:<10}{p.true_skill:>6.1f}{res['elo'][p.steam_id]:>6}{d['mu']:>9.3f}"
                         f"{d['sigma']:>7.3f}{d['rounds']:>7}{stp.get('hunts',0):>6}{hw:>8.1f}{dw:>8.1f}")
    return "\n".join(lines)


def main():
    configs = [
        ("Baseline (rating + dominance)",                    dict(selection="rating",   scoring="dominance")),
        ("C1: binary win/loss",                              dict(selection="rating",   scoring="binary")),
        ("C2: binary + margin multiplier",                   dict(selection="rating",   scoring="binary_margin")),
        ("A1: rotation quota (dominance)",                   dict(selection="rotation", scoring="dominance")),
        ("A2: fatigue +10pp/hunt (dominance)",               dict(selection="fatigue",  scoring="dominance")),
        ("A3: top3 weighted random (dominance)",             dict(selection="top3",     scoring="dominance")),
        ("A1 + C2: rotation + binary+margin",                dict(selection="rotation", scoring="binary_margin")),
        ("A1 + B1 + C2: rotation + surplus + bin+margin",    dict(selection="rotation", scoring="binary_margin", surplus=True)),
        ("A1 + B1 + C1: rotation + surplus + binary",        dict(selection="rotation", scoring="binary",        surplus=True)),
        ("A1 + B3 + C1: rotation + split roles + binary",    dict(selection="rotation", scoring="binary",        role_split=True)),
        ("A1 + B3 + C2: rotation + split roles + bin+margin",dict(selection="rotation", scoring="binary_margin", role_split=True)),
    ]
    results = {}
    print("Options compared on the fixed 8-player lobby, 500 matches each (seed 20261217)")
    print("=" * 135)
    for name, cfg in configs:
        res = run_config(name, cfg, scenario="regular", matches=500)
        results[name] = res
        print(summarize(res))
    print()
    # detail tables for key configs
    key_names = [
        "Baseline (rating + dominance)",
        "A1: rotation quota (dominance)",
        "C1: binary win/loss",
        "C2: binary + margin multiplier",
        "A1 + B1 + C2: rotation + surplus + bin+margin",
        "A1 + B3 + C1: rotation + split roles + binary",
    ]
    for name in key_names:
        res = results[name]
        print("=" * 110)
        print(name)
        print("=" * 110)
        print(detail_table(res))
        if res["ratings"].role_split:
            hs = [(p.steam_id, res["det"][p.steam_id]["muH"]) for p in res["players"]
                  if p.steam_id in res["det"] and res["det"][p.steam_id]["muH"] is not None]
            ds = [(p.steam_id, res["det"][p.steam_id]["muD"]) for p in res["players"]
                  if p.steam_id in res["det"] and res["det"][p.steam_id]["muD"] is not None]
            print("corr true vs muH (hunter role):", round(pearson(
                [p.true_skill for p in res["players"] if p.steam_id in [x[0] for x in hs]],
                [x[1] for x in hs]), 3))
            print("corr true vs muD (hider role):", round(pearson(
                [p.true_skill for p in res["players"] if p.steam_id in [x[0] for x in ds]],
                [x[1] for x in ds]), 3))
        else:
            print("corr true vs mu:", round(pearson(
                [p.true_skill for p in res["players"] if p.steam_id in res["det"]],
                [res["det"][p.steam_id]["mu"] for p in res["players"] if p.steam_id in res["det"]]), 3))
        b = res["stats"]["by_size"]
        if b:
            print("by hiders: n, actual hunter win%, predicted%")
            for k in sorted(b):
                wins, n, psum, ssum = b[k]
                print(f"  {k}: {n}  {100*wins/n:5.1f}%  pred {100*psum/n:5.1f}%")
        print()

    # public-server check for the most promising configs
    print("=" * 135)
    print("PUBLIC SERVER scenario (16-player pool, activity, rosters 2-9, 5% bot matches), 500 matches each")
    print("=" * 135)
    pub_results = {}
    pub_configs = [
        ("Baseline (pub)",                          dict(selection="rating",   scoring="dominance")),
        ("A1 + B1 + C2 (pub)",                      dict(selection="rotation", scoring="binary_margin", surplus=True)),
        ("A1 + B3 + C1 (pub)",                      dict(selection="rotation", scoring="binary",        role_split=True)),
        ("A1 + B3 + C2 (pub)",                      dict(selection="rotation", scoring="binary_margin", role_split=True)),
    ]
    for name, cfg in pub_configs:
        res = run_config(name, cfg, scenario="public", matches=500)
        pub_results[name] = res
        print(summarize(res))
    print()
    for name, res in pub_results.items():
        print("=" * 110)
        print(name)
        print("=" * 110)
        print(detail_table(res))
        print()
    return results, pub_results


if __name__ == "__main__":
    main()
