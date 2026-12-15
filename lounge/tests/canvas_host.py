import uvicorn
from cottage.core import HOME, Core
from lounge.demo import demo
from lounge.runner import seed
from lounge.server import app_for

c = Core(HOME / "lounge.db")
seed(c)
demo(c, pause=True)
uvicorn.run(app_for(c), host="127.0.0.1", port=7788)
