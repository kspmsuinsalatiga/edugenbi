-- Pos 1 ARIS accepts any valid menu combination within the Rp100,000 group balance.
-- There is no minimum meal/porsi requirement; meal_portions is informational receipt data.
ALTER TABLE private.aris_purchases
  DROP CONSTRAINT IF EXISTS aris_purchases_meal_portions_check;

ALTER TABLE private.aris_purchases
  ADD CONSTRAINT aris_purchases_meal_portions_check
  CHECK (meal_portions >= 0);
