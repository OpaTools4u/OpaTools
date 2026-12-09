import os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import app
os.chdir(app.core.BASE)
app.main()

