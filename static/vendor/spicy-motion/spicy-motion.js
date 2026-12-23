/* Spicy motion primitives, revision 0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc.
 * Original Spring.ts: Spikerko/spicy-lyrics (AGPL-3.0), with Fraktality MIT origin.
 * cubic-spline 3.0.3: Morgan Herlocker (MIT). See NOTICE.txt and adjacent licences.
 * Rebuild: node tools/build_spicy_motion.cjs. Complete sources are in ./source/.
 * This component contains no Spotify account, network, DOM or playback code. */
(function(global){'use strict';
// Port of https://github.com/Fraktality/spr/blob/master/spr.lua — Original Copyright (c) Fraktality, MIT License

const SLEEP_OFFSET_SQ_LIMIT = (1 / 3840) ** 2;
const SLEEP_VELOCITY_SQ_LIMIT = 1e-2 ** 2;
const EPS = 1e-5;

const pi = Math.PI;
const exp = Math.exp;
const sin = Math.sin;
const cos = Math.cos;
const sqrt = Math.sqrt;

class Spring {
	d;
	f;
	g;
	p;
	v;

	constructor(startPosition, frequency, dampingRatio, goal) {
		this.d = dampingRatio;
		this.f = frequency;
		this.g = goal ?? startPosition;
		this.p = startPosition;
		this.v = 0;
	}

	Step(dt) {
		const d = this.d;
		const f = this.f * (2 * pi); // Hz -> Rad/s
		const g = this.g;
		let p = this.p;
		let v = this.v;

		if (d === 1) { // critically damped
			const q = exp(-f * dt);
			const w = dt * q;

			const c0 = q + w * f;
			const c2 = q - w * f;
			const c3 = w * f * f;

			const o = p - g;
			p = o * c0 + v * w + g;
			v = v * c2 - o * c3;

		} else if (d < 1) { // underdamped
			const q = exp(-d * f * dt);
			const c = sqrt(1 - d * d);

			const i = cos(dt * f * c);
			const j = sin(dt * f * c);

			let z;
			if (c > EPS) {
				z = j / c;
			} else {
				const a = dt * f;
				z = a + ((a * a) * (c * c) * (c * c) / 20 - c * c) * (a * a * a) / 6;
			}

			let y;
			if (f * c > EPS) {
				y = j / (f * c);
			} else {
				const b = f * c;
				y = dt + ((dt * dt) * (b * b) * (b * b) / 20 - b * b) * (dt * dt * dt) / 6;
			}

			const o = p - g;
			p = (o * (i + z * d) + v * y) * q + g;
			v = (v * (i - z * d) - o * (z * f)) * q;

		} else { // overdamped
			const c = sqrt(d * d - 1);

			const r1 = -f * (d + c);
			const r2 = -f * (d - c);

			const ec1 = exp(r1 * dt);
			const ec2 = exp(r2 * dt);

			const o = p - g;
			const co2 = (v - o * r1) / (2 * f * c);
			const co1 = ec1 * (o - co2);

			p = co1 + co2 * ec2 + g;
			v = co1 * r1 + co2 * ec2 * r2;
		}

		this.p = p;
		this.v = v;
		return p;
	}

	CanSleep() {
		if (this.v * this.v > SLEEP_VELOCITY_SQ_LIMIT) return false;
		const offset = this.p - this.g;
		if (offset * offset > SLEEP_OFFSET_SQ_LIMIT) return false;
		return true;
	}

	GetGoal() {
		return this.g;
	}

	SetGoal(goal, replacePosition) {
		this.g = goal;
		if (replacePosition) {
			this.p = goal;
			this.v = 0;
		}
	}

	SetDampingRatio(dampingRatio) {
		this.d = dampingRatio;
	}

	SetFrequency(frequency) {
		this.f = frequency;
	}
}

const Spline = class Spline {
  constructor(xs, ys) {
    this.xs = xs;
    this.ys = ys;
    this.ks = this.getNaturalKs(new Float64Array(this.xs.length));
  }

  getNaturalKs(ks) {
    const n = this.xs.length - 1;
    const A = zerosMat(n + 1, n + 2);

    for (
      let i = 1;
      i < n;
      i++ // rows
    ) {
      A[i][i - 1] = 1 / (this.xs[i] - this.xs[i - 1]);
      A[i][i] =
        2 *
        (1 / (this.xs[i] - this.xs[i - 1]) + 1 / (this.xs[i + 1] - this.xs[i]));
      A[i][i + 1] = 1 / (this.xs[i + 1] - this.xs[i]);
      A[i][n + 1] =
        3 *
        ((this.ys[i] - this.ys[i - 1]) /
          ((this.xs[i] - this.xs[i - 1]) * (this.xs[i] - this.xs[i - 1])) +
          (this.ys[i + 1] - this.ys[i]) /
            ((this.xs[i + 1] - this.xs[i]) * (this.xs[i + 1] - this.xs[i])));
    }

    A[0][0] = 2 / (this.xs[1] - this.xs[0]);
    A[0][1] = 1 / (this.xs[1] - this.xs[0]);
    A[0][n + 1] =
      (3 * (this.ys[1] - this.ys[0])) /
      ((this.xs[1] - this.xs[0]) * (this.xs[1] - this.xs[0]));

    A[n][n - 1] = 1 / (this.xs[n] - this.xs[n - 1]);
    A[n][n] = 2 / (this.xs[n] - this.xs[n - 1]);
    A[n][n + 1] =
      (3 * (this.ys[n] - this.ys[n - 1])) /
      ((this.xs[n] - this.xs[n - 1]) * (this.xs[n] - this.xs[n - 1]));

    return solve(A, ks);
  }

  /**
   * inspired by https://stackoverflow.com/a/40850313/4417327
   */
  getIndexBefore(target) {
    let low = 0;
    let high = this.xs.length;
    let mid = 0;
    while (low < high) {
      mid = Math.floor((low + high) / 2);
      if (this.xs[mid] < target && mid !== low) {
        low = mid;
      } else if (this.xs[mid] >= target && mid !== high) {
        high = mid;
      } else {
        high = low;
      }
    }
    return low + 1;
  }

  at(x) {
    let i = this.getIndexBefore(x);
    const t = (x - this.xs[i - 1]) / (this.xs[i] - this.xs[i - 1]);
    const a =
      this.ks[i - 1] * (this.xs[i] - this.xs[i - 1]) -
      (this.ys[i] - this.ys[i - 1]);
    const b =
      -this.ks[i] * (this.xs[i] - this.xs[i - 1]) +
      (this.ys[i] - this.ys[i - 1]);
    const q =
      (1 - t) * this.ys[i - 1] +
      t * this.ys[i] +
      t * (1 - t) * (a * (1 - t) + b * t);
    return q;
  }
};

function solve(A, ks) {
  const m = A.length;
  let h = 0;
  let k = 0;
  while (h < m && k <= m) {
    let i_max = 0;
    let max = -Infinity;
    for (let i = h; i < m; i++) {
      const v = Math.abs(A[i][k]);
      if (v > max) {
        i_max = i;
        max = v;
      }
    }

    if (A[i_max][k] === 0) {
      k++;
    } else {
      swapRows(A, h, i_max);
      for (let i = h + 1; i < m; i++) {
        const f = A[i][k] / A[h][k];
        A[i][k] = 0;
        for (let j = k + 1; j <= m; j++) A[i][j] -= A[h][j] * f;
      }
      h++;
      k++;
    }
  }

  for (
    let i = m - 1;
    i >= 0;
    i-- // rows = columns
  ) {
    var v = 0;
    if (A[i][i]) {
      v = A[i][m] / A[i][i];
    }
    ks[i] = v;
    for (
      let j = i - 1;
      j >= 0;
      j-- // rows
    ) {
      A[j][m] -= A[j][i] * v;
      A[j][i] = 0;
    }
  }
  return ks;
}

function zerosMat(r, c) {
  const A = [];
  for (let i = 0; i < r; i++) A.push(new Float64Array(c));
  return A;
}

function swapRows(m, k, l) {
  let p = m[k];
  m[k] = m[l];
  m[l] = p;
}

const curves=Object.freeze({
  scale:new Spline([0,.7,1],[.95,1.0505,1]),
  letterScale:new Spline([0,.7,1],[.95,1.175,1]),
  y:new Spline([0,.9,1],[.01,-1/60,0]),
  letterY:new Spline([0,.9,1],[.01,-1/56,0]),
  glow:new Spline([0,.15,.6,1],[0,1,1,0])
});
global.CvSpicyMotion=Object.freeze({Spring,Spline,curves,revision:'0ecf3925aac0e9b76b9095ee23b6d5118d9a18cc'});
})(window);
