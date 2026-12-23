"use client";

import { forwardRef, useEffect, useImperativeHandle, useRef, useState } from "react";

const siteKey = process.env.NEXT_PUBLIC_TURNSTILE_SITE_KEY?.trim() || "";

const TurnstileCaptcha = forwardRef(function TurnstileCaptcha({ onToken }, ref) {
  const containerRef = useRef(null);
  const widgetIdRef = useRef(null);
  const [status, setStatus] = useState("loading");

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
      onToken("");
      return;
    }

    let cancelled = false;
    let scriptElement = null;

    const handleScriptError = () => {
      if (!cancelled) setStatus("error");
    };

    const renderWidget = () => {
      if (cancelled || !containerRef.current || !window.turnstile || widgetIdRef.current !== null) return;
      try {
        widgetIdRef.current = window.turnstile.render(containerRef.current, {
          sitekey: siteKey,
          callback: (token) => {
            onToken(token);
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
          "error-callback": () => {
            onToken("");
            setStatus("error");
          }
        });
      } catch {
        setStatus("error");
      }
    };

    const existingScript = document.querySelector('script[data-trucksafe-turnstile="true"]');
    if (window.turnstile) {
      renderWidget();
    } else if (existingScript) {
      existingScript.addEventListener("load", renderWidget);
      existingScript.addEventListener("error", handleScriptError);
      scriptElement = existingScript;
    } else {
      scriptElement = document.createElement("script");
      scriptElement.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
      scriptElement.async = true;
      scriptElement.defer = true;
      scriptElement.dataset.trucksafeTurnstile = "true";
      scriptElement.addEventListener("load", renderWidget);
      scriptElement.addEventListener("error", handleScriptError);
      document.head.appendChild(scriptElement);
    }

    return () => {
      cancelled = true;
      if (scriptElement) {
        scriptElement.removeEventListener("load", renderWidget);
        scriptElement.removeEventListener("error", handleScriptError);
      }
      if (widgetIdRef.current !== null && window.turnstile) {
        window.turnstile.remove(widgetIdRef.current);
        widgetIdRef.current = null;
      }
    };
  }, [onToken]);

  return (
    <div className="captcha-wrap" aria-live="polite">
      <div ref={containerRef} className="turnstile-widget" />
      {status === "missing" && <p className="captcha-status" role="alert">אימות האבטחה עדיין לא הוגדר בסביבת האתר.</p>}
      {status === "error" && <p className="captcha-status" role="alert">לא ניתן לטעון את אימות האבטחה. בדוק את החיבור ונסה לרענן את הדף.</p>}
      {status === "expired" && <p className="captcha-status" role="status">האימות פג תוקף. יש להשלים אותו שוב.</p>}
    </div>
  );
});

TurnstileCaptcha.displayName = "TurnstileCaptcha";

export default TurnstileCaptcha;
