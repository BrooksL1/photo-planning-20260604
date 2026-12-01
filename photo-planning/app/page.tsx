import Link from "next/link";
import styles from "./home.module.css";

function ToolIcon({ kind }: { kind: "sun" | "training" | "photos" | "ruler" | "speech" | "house" }) {
  return (
    <svg viewBox="0 0 64 64" fill="none" aria-hidden="true">
      {kind === "house" ? (
        <>
          <path d="M8 30 32 10l24 20M14 25v29h36V25M26 54V38h12v16" />
          <path d="M44 14v7" />
        </>
      ) : kind === "sun" ? (
        <>
          <path d="M8 43h48M13 51h38M18 43a14 14 0 0 1 28 0M32 9v8M10 21l6 6M54 21l-6 6" />
          <circle cx="32" cy="31" r="22" strokeDasharray="1 7" opacity=".3" />
        </>
      ) : kind === "ruler" ? (
        <>
          <path d="M15 7h24l11 11v39H15zM39 7v12h11" />
          <path d="m20 43 17-17 10 10-17 17zM25 38l4 4M30 33l4 4M35 28l4 4" />
        </>
      ) : kind === "speech" ? (
        <>
          <path d="M10 24h10l14-12v40L20 40H10zM42 22a14 14 0 0 1 0 20M49 14a25 25 0 0 1 0 36" />
        </>
      ) : kind === "photos" ? (
        <>
          <rect x="13" y="12" width="40" height="42" rx="4" />
          <path d="M7 19v34a7 7 0 0 0 7 7h32M18 43l10-12 8 8 6-6 6 10" />
          <circle cx="41" cy="23" r="4" />
        </>
      ) : (
        <>
          <path d="m13 44 12-14 9 8 16-24M39 14h11v11M12 52h41" />
          <circle cx="16" cy="16" r="4" opacity=".4" />
        </>
      )}
    </svg>
  );
}

export default function Home() {
  return (
    <div className={styles.home}>
      <header className={styles.header}>
        <Link href="/" className={styles.brand}>
          brooks<span>L</span>
        </Link>
        <span>SMALL TOOLS. REAL LIFE.</span>
        <a href="#tools">Explore the tools ↓</a>
      </header>
      <main className={styles.main}>
        <section className={styles.intro}>
          <div className={styles.introLabel}>
            <span /> A PERSONAL TOOLBOX, ALWAYS GROWING
          </div>
          <h1>
            Find the light.
            <br />
            Put in <em>the work.</em>
          </h1>
          <p>
            A few things I built to make more of the day.
            <br />
            For the places worth seeing and the goals worth chasing.
          </p>
          <div className={styles.heroDetail} aria-hidden="true">
            <div />
            <span>
              LOOK OUTWARD
              <br />
              KEEP MOVING
            </span>
          </div>
        </section>
        <section id="tools" className={styles.tools} aria-label="Tools">
          <div className={styles.sectionLabel}>
            <span>THE TOOLBOX</span>
            <span className={styles.desktopCount}>01 — 05</span>
            <span className={styles.mobileCount}>05 TOOLS / 06 SPACES</span>
          </div>
          <Link
            href="/PhotoPlanning"
            prefetch={false}
            className={`${styles.tool} ${styles.photo}`}
          >
            <div className={styles.toolIcon}>
              <ToolIcon kind="sun" />
            </div>
            <div className={styles.toolBody}>
              <span className={styles.number}>01 / GET OUTSIDE</span>
              <h2>Photo Planning</h2>
              <p>
                Good photographs start with good light. Find golden hour, blue
                hour, and what’s happening in the sky — wherever you’re headed.
              </p>
              <span className={styles.open}>
                Find your light <span>↗</span>
              </span>
            </div>
            <div className={styles.photoArt} aria-hidden="true">
              <div className={styles.sun} />
              <div className={styles.horizon} />
              <div className={styles.hill} />
              <span>THE BEST LIGHT IS AHEAD.</span>
            </div>
          </Link>
          <Link
            href="/training"
            prefetch={false}
            className={`${styles.tool} ${styles.training}`}
          >
            <div className={styles.toolIcon}>
              <ToolIcon kind="training" />
            </div>
            <div className={styles.toolBody}>
              <span className={styles.number}>02 / SHOW UP</span>
              <h2>Training</h2>
              <p>
                The road to 45. A morning training plan and workout journal for
                a faster 5K, a 45-minute 10K, and a 57-minute RX Murph.
              </p>
              <span className={styles.open}>
                Put in the work <span>↗</span>
              </span>
            </div>
            <div className={styles.trainingArt} aria-hidden="true">
              <strong>
                45<span>↗</span>
              </strong>
              <span>THREE GOALS. ONE MORNING AT A TIME.</span>
            </div>
          </Link>
          <a href="https://pdf.brooksl.com" className={`${styles.tool} ${styles.training}`}>
            <div className={styles.toolIcon}><ToolIcon kind="ruler" /></div>
            <div className={styles.toolBody}>
              <span className={styles.number}>03 / MEASURE THE PLAN</span>
              <h2>PDF Scaler (ChatGPT)</h2>
              <p>Set the scale on a blueprint, then measure distances and areas directly on the PDF. Your drawings stay in your browser.</p>
              <span className={styles.open}>Measure your plans <span>↗</span></span>
            </div>
            <div className={styles.trainingArt} aria-hidden="true"><strong>1″<span>=20′</span></strong><span>SCALE. MEASURE. TAKE OFF.</span></div>
          </a>
          <Link href="/text-to-speech" prefetch={false} className={`${styles.tool} ${styles.training}`}>
            <div className={styles.toolIcon}><ToolIcon kind="speech" /></div>
            <div className={styles.toolBody}>
              <span className={styles.number}>04 / LISTEN INSTEAD</span>
              <h2>Text to Speech</h2>
              <p>Paste in an article, a draft, or a long email and have it read aloud. Choose a voice, set the speed, and listen anywhere. It all runs in your browser.</p>
              <span className={styles.open}>Hear it read <span>↗</span></span>
            </div>
            <div className={styles.trainingArt} aria-hidden="true"><strong>Aa<span>▸)))</span></strong><span>PASTE IT. HEAR IT.</span></div>
          </Link>
          <a href="/basement.html" className={`${styles.tool} ${styles.training}`}>
            <div className={styles.toolIcon}><ToolIcon kind="house" /></div>
            <div className={styles.toolBody}>
              <span className={styles.number}>05 / WALK THE PLAN</span>
              <h2>Basement Walkthrough</h2>
              <p>A 3D model of the basement floor plan with 9′ clear ceilings. Walk through every room or look down on the whole floor.</p>
              <span className={styles.open}>Take the tour <span>↗</span></span>
            </div>
            <div className={styles.trainingArt} aria-hidden="true"><strong>9′<span>0″</span></strong><span>CLEAR CEILINGS. EVERY ROOM.</span></div>
          </a>
        </section>
        <footer className={styles.footer}>
          <span>brooksL.com</span>
          <span>Built for my days. Here for yours.</span>
        </footer>
      </main>
    </div>
  );
}
