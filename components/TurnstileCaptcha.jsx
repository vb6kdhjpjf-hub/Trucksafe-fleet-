"use client";

import { forwardRef, useEffect, useImperativeHandle, useRef, useState } from "react";

const siteKey = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY?.trim() || "";
const SCRIPT_SELECTOR = 'script[data-trucksafe-turnstile="true"]';
const SCRIPT_URL = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";

const TurnstileCaptcha = forwardRef(function TurnstileCaptcha({ onToken }, ref) {
  const containerRef = useRef(null);
  const widgetIdRef = useRef(null);
  const [status, setStatus] = useState("loading");
  const [errorCode, setErrorCode] = useState("");
  const [attempt, setAttempt] = useState(0);

  useImperativeHandle(ref, () => ({
    reset() {
      onToken("");
      if (typeof window !== "undefined" && window.turnstile && widgetIdRef.current !== null) {
        window.turnstile.reset(widgetIdRef.current);
      }
    }
  }), [onToken]);

  useEffect(() => {
    if (!siteKey) {
      setStatus("missing");
      setErrorCode("");
      onToken("");
      return;
    }

    let cancelled = false;
    let scriptElement = null;
    let timeoutId = null;

    const fail = (code = "script-load") => {
      if (cancelled) return;
      setStatus("error");
      setErrorCode(String(code));
      onToken("");
      const staleScript = document.querySelector(SCRIPT_SELECTOR);
      if (staleScript && !window.turnstile) staleScript.remove();
    };

    const renderWidget = () => {
      if (cancelled || !containerRef.current || widgetIdRef.current !== null) return;
      if (!window.turnstile) {
        fail("api-unavailable");
        return;
      }
      try {
        widgetIdRef.current = window.turnstile.render(containerRef.current, {
          sitekey: siteKey,
          callback: (token) => {
            onToken(token);
            setErrorCode("");
            setStatus("ready");
          },
          "expired-callback": () => {
            onToken("");
            setStatus("expired");
          },
          "timeout-callback": () => {
            onToken("");
            setStatus("expired");
          },
          "error-callback": (code) => fail(code || "widget-error")
        });
      } catch {
        fail("render-error");
      }
    };

    const handleScriptError = () => fail("script-load");

    if (window.turnstile) {
      renderWidget();
    } else {
      scriptElement = document.querySelector(SCRIPT_SELECTOR);
      if (scriptElement && /loaded|complete/.test(scriptElement.readyState || "")) {
        scriptElement.remove();
        scriptElement = null;
      }
      if (!scriptElement) {
        scriptElement = document.createElement("script");
        scriptElement.src = SCRIPT_URL;
        scriptElement.async = true;
        scriptElement.defer = true;
        scriptElement.dataset.trucksafeTurnstile = "true";
        document.head.appendChild(scriptElement);
      }
      scriptElement.addEventListener("load", renderWidget);
      scriptElement.addEventListener("error", handleScriptError);
      timeoutId = window.setTimeout(() => fail("script-timeout"), 12000);
    }

    return () => {
      cancelled = true;
      if (timeoutId !== null) window.clearTimeout(timeoutId);
      if (scriptElement) {
        scriptElement.removeEventListener("load", renderWidget);
        scriptElement.removeEventListener("error", handleScriptError);
      }
      if (widgetIdRef.current !== null && window.turnstile) {
        window.turnstile.remove(widgetIdRef.current);
        widgetIdRef.current = null;
      }
    };
  }, [onToken, attempt]);

  function retry() {
    onToken("");
    setErrorCode("");
    setStatus("loading");
    setAttempt((value) => value + 1);
  }

  return (
    <div className="captcha-wrap" aria-live="polite">
      <div ref={containerRef} className="turnstile-widget" />
      {status === "missing" && <p className="captcha-status" role="alert">אימות האבטחה עדיין לא הוגדר בסביבת האתר.</p>}
      {status === "error" && (
        <div className="captcha-status" role="alert">
          <p>לא ניתן לטעון את אימות האבטחה. בדוק את החיבור ונסה שוב.</p>
          {errorCode && <small dir="ltr">Turnstile: {errorCode}</small>}
          <button type="button" className="auth-switch" onClick={retry}>נסה לטעון שוב</button>
        </div>
      )}
      {status === "expired" && <p className="captcha-status" role="status">האימות פג תוקף. יש להשלים אותו שוב.</p>}
    </div>
  );
});

TurnstileCaptcha.displayName = "TurnstileCaptcha";

export default TurnstileCaptcha;
