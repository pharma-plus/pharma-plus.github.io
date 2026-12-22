-- A20 : rate-limiting sur l'Edge Function pharma-api
-- Table de compteurs par cle (ip:route ou user:route) avec fenetre de 60 secondes.
-- Acces reserve au service_role (Edge) via RLS deny-all pour anon/authenticated.
CREATE TABLE IF NOT EXISTS public.api_rate_limits (
  key text PRIMARY KEY,
  hits int NOT NULL DEFAULT 0,
  window_start timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.api_rate_limits ENABLE ROW LEVEL SECURITY;

-- Deny-all pour anon et authenticated : seul service_role (Edge) peut acceder.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = 'api_rate_limits'
      AND policyname = 'deny_all_anon_authenticated'
  ) THEN
    CREATE POLICY deny_all_anon_authenticated
      ON public.api_rate_limits
      FOR ALL
      TO anon, authenticated
      USING (false)
      WITH CHECK (false);
  END IF;
END $$;

-- Index pour nettoyage des fenetres expirees.
CREATE INDEX IF NOT EXISTS idx_api_rate_limits_window_start
  ON public.api_rate_limits (window_start);

-- Commentaire documentaire.
COMMENT ON TABLE public.api_rate_limits IS 'Compteurs de rate-limiting Edge (fenetre 60s). Acces service_role uniquement.';
